# Codex with SSH and Remote Control

All three variants include native Codex, Herdr Core, Git, GitHub CLI, Python with pip
and venv, uv/uvx, jq, unzip, curl, OpenSSH client, `just` and GNU `time` (`/usr/bin/time`).
They run as `codex` (UID/GID `1000:1000`) with Bash and key-only Dropbear SSH
on port `2222`.

| GHCR tag | Base | Purpose |
| --- | --- | --- |
| `latest` | Python slim on Debian | Documentation, reviews and Python tests with prebuilt dependencies |
| `latest-full` | Same Debian base and tools as `latest` | Node.js with npm/npx, C/C++ builds, Make, pkg-config, Cairo, Fontconfig, Go, Zsh, mise, Docker CLI, Compose and Buildx |
| `latest-rea` | `latest-full` | REA with Ghidra, JADX provider and JDK, Binwalk, esptool, hex viewers, ARM and RISC-V binutils, Unicorn, ARM Linux GCC and qemu-arm |

[images.json](https://raw.githubusercontent.com/zewelor/codex-images/catalog/images.json)
on the `catalog` branch lists each variant, its purpose and its multi-platform
image digest. The descriptions use the Python, Node.js, Go and JDK versions
selected in the [Dockerfile](Dockerfile). For image tags, the catalog shows
only the numeric version prefix. The workflow updates the file once all
published images are publicly readable. Use the digest to select an exact build.

The full build extends the lean stage with development packages, Go from the
official Go image, and the Docker client and plugins from the Docker CLI image.
All variants use the GitHub CLI release archive for the target architecture.
The build verifies its SHA-256 against the release checksums.
Docker CLI needs a separate daemon. The image provides no daemon or socket.
All variants clear APT lists after installation. Removing files inherited from
a base layer does not reduce the bytes downloaded for that layer.

The [Dockerfile](Dockerfile) pins Codex and checks the architecture-specific
archive against its SHA-256 digest in the GitHub release before extraction.

Connection logs omit TCP connect/disconnect noise before authentication. Successful
logins, authentication failures and server errors remain on stderr. The Bash/sed
wrapper forwards shutdown signals and drains logs before returning the server status.

## Engineering plugin in a fresh Codex profile

All three images include an offline marketplace at `/opt/marketplace`. The
[Dockerfile](Dockerfile) pins a public [agents-skills](https://github.com/zewelor/agents-skills)
commit in a Git `ADD` instruction. The catalog lists only
`engineering@zewelor`. The complete plugin includes its skill references,
agent metadata and MCP configuration. Its DeepWiki and GitHub Grep services
still need network access.

To enable names such as `engineering:own-it`, run the image's
[setup script](codex-setup.sh) once for a fresh profile as the Codex user
with the same writable `CODEX_HOME`.

```bash
/usr/local/bin/codex-setup
```

The script registers the local marketplace and installs the plugin offline.
It takes no arguments and works from any directory. The caller decides when
to initialize a profile. Skip setup for existing profiles to preserve user
settings.

hbox overrides the image command. For a fresh profile, hbox must run
`/usr/local/bin/codex-setup` with `HOME=/sandbox` and `CODEX_HOME=/sandbox/.codex`
after trusting `/sandbox/work` and before authentication and agent startup.
With that exact pair of paths, setup also copies the bundled
[hbox guidance](hbox-agents.md) to `$CODEX_HOME/AGENTS.md`, preserving existing
files and symlinks. Project instructions stay in the checkout and apply
alongside the global guidance. Other profiles get only the plugin.
If setup fails, hbox must stop before launching Codex.

## Automatic updates

[Renovate](.github/renovate.json) opens update branches on Mondays
(Europe/Lisbon). Codex gets its own branch so a failed update elsewhere
doesn't block it. All other tracked dependencies, including GitHub Actions
and base images, share one branch. Ghidra and the JADX bridge follow the
installed REA release.

On Mondays Renovate also checks the tip of `zewelor/agents-skills` on `main`
and updates the pinned commit in the weekly batch. This dependency skips the
seven-day delay because frequent commits would keep resetting it. The image
build picks up the new plugin after merge. Existing profiles keep their settings.

Other dependencies retain the seven-day release-age policy. Renovate can update existing
branches and automerge them after checks pass on any day.

The [image workflow](.github/workflows/image.yml) checks affected variants
on pull requests and Renovate pushes. Pushes to `main`, weekly rebuilds and
manual runs on `main` can publish to `ghcr.io/zewelor/codex` after all checks pass.
Manual runs on other branches only verify the images.

## Firmware and Android analysis

Build `codex:latest-rea` with `just rea` for offline analysis. Supply the input
files separately. The image contains no firmware, analysis projects or credentials.
Run these commands from a writable project directory.

```bash
rea --version
rea inspect-artifact "$PWD/firmware.bin" --json
rea doctor --provider ghidra --provider jadx --json
codex mcp get rea
rea inspect-android-package "$PWD/app.apk" --json
```

The image can inspect a read-only input with networking disabled.

```bash
docker run --rm --network none --cap-drop ALL \
  --mount "type=bind,src=$PWD/firmware.bin,dst=/tmp/firmware.bin,readonly" \
  codex:latest-rea rea inspect-artifact /tmp/firmware.bin --json
```

The image includes `7z`, `xxd`, `hexdump`, `hexyl`, `hexedit` and `vbindiff`.
Use `rea-python` for pyelftools, Construct, Kaitai Struct runtime, Capstone,
Unicorn, Scapy and Bleak. This leaves the default Python environment available for
projects. Installing Bleak does not grant access to a Bluetooth adapter.
TShark is omitted. Analyze saved captures separately if needed.

For 32-bit ARM Linux programs, compile with `arm-linux-gnueabihf-gcc` and run
with `qemu-arm ./a.out` (`QEMU_LD_PREFIX` defaults to `/usr/arm-linux-gnueabihf`;
pass `-L` to use another sysroot). The image includes the hard-float C headers
and libraries and only the ARM user-mode emulator, and omits cross-GCC LTO and
sanitizer runtimes (`-flto`, `-fsanitize=address`/`undefined`).

The build reads the verified Ghidra version from the installed `rea-agents`
package (`dist/ghidra/GhidraReleasePolicy.js`) and installs Ghidra under
`/opt/ghidra`. To keep the analysis image smaller for offline headless use,
the build omits Ghidra documentation, uninstalled extensions, live-debugger,
server, BSim and PyGhidra modules, source archives, non-Linux host binaries,
Windows typeinfo/symbol tables, and the MSVC `FunctionID` `.fidbf` signature
databases. It also prunes optional
`frida` sources, source maps, Windows `.pdb` symbols and non-target platform
native packages from `/opt/rea`. The `rea` variant installs headless OpenJDK
directly and omits `jmods` (`java`, `javac` and `jar` remain available; `jlink`
is not). The ARM64 build compiles the native
decompiler from the same Ghidra release using the build host's toolchain.
The AMD64 build uses the bundled Linux decompiler. The build verifies the
Ghidra archive against the SHA-256 digest in its GitHub release.

REA uses [jadx-headless-mcp](https://github.com/1013503897/jadx-headless-mcp)
for Android analysis. Use `rea inspect-android-method` to decompile a method.
The image omits the standalone `jadx` command.
The build reads the JAR URL, SHA-256 and source revision from the installed
`rea-agents` package (`dist/android/JadxRelease.js`). Renovate updates the bridge
with REA. The build downloads the license at that revision and checks its
SHA-256 separately so a license change requires review.

REA locates `analyzeHeadless` under `GHIDRA_INSTALL_DIR` and uses its default
startup timeout. The image supplies `GHIDRA_INSTALL_DIR`, `QEMU_LD_PREFIX` and
`REA_JADX_MCP_JAR` through `/etc/profile.d/rea.sh`. Herdr Core
reads the login profile on implicit startup, so new terminals get the image
defaults even when OpenShell clears the environment. The profile preserves
nonempty overrides. Direct `openshell sandbox exec --no-login-shell` commands
skip the profile. Use a login shell or supply the variables with `--env`.

OpenShell [blocks signals to process groups](https://github.com/ai-openshell/openshell/blob/v0.1.13/crates/openshell-sandbox/src/linux/child_seccomp.rs#L273-L282).
REA 7.2.0 can return `cleanup_incomplete` with `kill EPERM` after Ghidra or
JADX produces a result. Check the exit status and the reported resources
before reusing the sandbox. A successful `rea doctor` check covers setup only.

### REA in Codex

The REA variant exposes the bundled `reverse-engineer-anything` skill through
`/etc/codex/skills` and registers the local REA MCP server in
`/etc/codex/config.toml`. This works with a mounted or empty home directory.
REA registers its full catalog so Codex can find native and Android tools
with `tool_search` and load their schemas on demand. If a search during
startup returns no matches, retry once REA is ready. With REA's `hot-cold`
profile, Codex 0.180.0 still sees only the initial five tools after
`discover_tools` reports additional matches.

Use the scoped `rea doctor` command above to check both analysis engines.
Its exit status and `healthy` describe the requested checks. The broader
`environment_healthy` can be false. In REA 7.2.0, `--client codex --skill`
checks a user installation under `~/.codex` and `~/.agents` and can report
the system-wide integration as missing. Check the effective configuration in
Codex before running `rea setup`, which writes a second registration in your home.

Renovate reads the Dockerfile annotations for GitHub releases, Python packages and the
`rea-agents` npm package. Debian packages, including the selected JDK major
and cross-binutils, follow APT when their installation layers rebuild.

## Package decisions

- Copy all of `/opt/codex` recursively, preserving metadata and future upstream files.
  A binary allowlist previously omitted `codex-code-mode-host` and broke desktop tools.
- Exclude only `codex-resources/voice`, before copying to the runtime image.
  Its host audio runtime has no required use in this deployment; ordinary SSH does
  not forward laptop audio devices. Restore it only for a concrete use case.
- Symlink `codex`, `codex-code-mode-host` and upstream `rg` into `/usr/local/bin`
  for shell `PATH` access. Do not install a second ripgrep from Debian.
- Keep Codex's bundled `codex-resources/bwrap` and `codex-resources/zsh/bin/zsh`
  for internal execution. The `full` and `rea` variants also install Debian's
  `zsh` on `PATH`; SSH login still uses Bash from the base image.
- `codex-code-mode-host` embeds V8; it needs no separate JavaScript installation.
- Choose `full` or `rea` for JavaScript projects and MCP servers launched by
  `npx`. The REA CLI itself runs on Node.js. Both images include npm and npx
  from the official Node slim image, without Node development headers or Yarn.
  The build strips symbols from Node and mise before storing them in the image.
- Python is available as both `python` and `python3`. Create project environments
  with `python -m venv .venv` and install dependencies with `.venv/bin/pip`.
- `HERDR_CORE_VERSION` tracks upstream GitHub tags through Renovate. The build
  downloads the Linux archive for its architecture from the versioned release
  manifest and verifies its SHA-256 checksum. The CLI is available as `hc`.

The desktop starts `codex app-server` over SSH; no separate service or port is
needed. For terminal use, run `codex --no-daemon`. The managed daemon requires
process-tracking tools omitted from the default variant.

Over SSH, run `hc run --bg --name work` to start a shell, `hc ls` to list
terminals and `hc attach work` to reattach. When SSH is enabled, the entrypoint
starts Herdr Core with the container environment so its terminals can use the
MCP credential. Its processes survive SSH disconnects and end when the container
stops. If the core is stopped, run `hc server start` from SSH before launching
terminals to pick up the SSH environment.

## Runtime setup

The default command is `/usr/local/bin/codex-entrypoint`. It prepares the mounted
home and starts the services selected by two independent environment variables:

| `SSH_ENABLED` | `CODEX_REMOTE_CONTROL_ENABLED` | Services |
| --- | --- | --- |
| `true` (default) | `false` (default) | SSH only |
| `false` | `true` | Remote Control only |
| `true` | `true` | SSH and Remote Control in one container |
| `false` | `false` | Configuration error |

Only the literal values `true` and `false` are accepted; invalid values fail before
initialization. These flags are read at startup, so changing them requires replacing
the container and ends its processes. The entrypoint forwards shutdown to the selected
services. In SSH-only or Remote Control-only mode, the container exits with a nonzero
status if the selected service exits. When both are enabled, SSH failure stops the
container, while Remote Control failure is logged and retried every 30 seconds with
SSH still available. A running container therefore does not prove Remote Control is
connected; check its logs and verify a connection. After a login expires, use SSH to
run `codex logout` and `codex login --device-auth`; a retry uses the renewed login.
Remote Control runs in the foreground with the existing Codex login stored in home;
the image neither creates nor copies operator credentials.

Supply these paths; operator credentials and settings belong in the runtime:

| Path | Requirement |
| --- | --- |
| `/home/codex` | Writable by UID 1000; persist to retain projects, credentials and sessions. |
| `/home/codex/.ssh/authorized_keys` | Read-only public keys, readable by UID 1000, no group/other write permission. |
| `/etc/dropbear` | Writable by UID 1000 when generating a host key; persist (or mount an existing `0400`/`0600` key read-only) to retain SSH host keys. |

Keep home and `.ssh` writable only by their owner. Protect credential storage and backups.

The entrypoint creates missing home directories, sets home permissions to `0700`, and
sets `.ssh` to `0700` if it is writable by group or others. Already-safe `.ssh` directories
retain their permissions, including root-owned or read-only mounts with readable keys.
An unsafe directory that cannot be secured stops startup. SSH inputs are required and
prepared only when SSH is enabled.
It reuses an existing host key (preserving already-safe `0400`/`0600` permissions, including
read-only mounts) and generates one only when missing; preserve its storage to retain
the trusted fingerprint. No host key or authorized operator key is baked into the image.

| Environment variable | Default and contract |
| --- | --- |
| `SSH_LISTEN` | `2222`; accepts Dropbear's `[address:]port`. Use `127.0.0.1:2222` for access exclusively through a Pod port-forward. |
| `SSH_HOST_KEY` | `/etc/dropbear/dropbear_ed25519_host_key`; requires writable persistent storage when generating a missing key, or a readable existing key with no group/other permissions (such as a read-only Secret). For a home-only PVC, select `/home/codex/.ssh/dropbear_ed25519_host_key`. |
| `SSH_AUTHORIZED_KEYS_FILE` | `/home/codex/.ssh/authorized_keys`; an existing readable, nonempty public-key file with SSH-compatible ownership and permissions. A different source is copied into home with mode `0600`, supporting a read-only ConfigMap mount. |
| `CODEX_AGENTS_FILE` | Unset; when supplied, must name a readable file and manages the `/home/codex/.codex/AGENTS.md` symlink. Otherwise existing instructions are preserved. |

SSH passes the container environment to authenticated sessions, including an optional
MCP credential. Treat SSH users as having the container's application identity and do not print
the environment or token during validation. The runtime owns the listener exposure and credentials.

Herdr Core reads `/home/codex/.config/herdr-core/config.toml` by default.
Existing Herdr TUI settings, plugin files and sessions are separate from Herdr Core.

When the container runtime supplies isolation, set `~/.codex/config.toml`:

```toml
sandbox_mode = "danger-full-access"
```

Codex does not disable its sandbox automatically. Its bundled Bubblewrap
requires permission to create user namespaces. The desktop session's permissions must
also allow this mode. `approval_policy` defaults to `on-request`.
See [isolation guidance](https://learn.chatgpt.com/docs/agent-approvals-security).

## Desktop connection

```sshconfig
Host codex-remote
    HostName YOUR_HOST
    Port 2222
    User codex
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
```

```bash
ssh codex-remote 'codex --version'
ssh -t codex-remote 'codex login --device-auth'
```

Enable [device authentication](https://learn.chatgpt.com/docs/auth#login-on-headless-devices)
for the account/workspace, then add the SSH host under **Settings > Connections**
and select a remote project folder. See [desktop SSH setup](https://learn.chatgpt.com/docs/remote-connections#connect-to-an-ssh-host).

## Build and test

```bash
just
./smoke-test.sh codex
just full
VARIANT=full ./smoke-test.sh codex:latest-full
just rea
VARIANT=rea ./smoke-test.sh codex:latest-rea
```

Smoke requires Docker, `ssh-keygen` and Python 3 on the test host. It checks SSH
access restrictions, the Bash login shell, Python/pip/venv, GitHub CLI, curl,
app-server command execution and
`codex-code-mode-host --help` over SSH. It also checks home/state/host-key
persistence across replacement, filtered TCP probes, startup errors and shutdown
with an active SSH session. On `full` and `rea`, it checks mise and Node.js,
installs a local npm package and runs its CLI with npx as UID 1000 without
registry access. On `lean`, it checks that Node.js, npm and npx are absent.
It checks access to the synthetic MCP credential in a Herdr Core terminal and
verifies that a terminal stays available after reconnecting over SSH. Test
resources are cleaned up.

For each variant, smoke also bypasses the image command, installs the plugin
offline in a fresh hbox-style profile and checks enabled names through
`skills/list` on two successive Codex app-server starts. It verifies that
`codex debug prompt-input` includes the bundled guidance alongside project
instructions, that existing instructions survive and that ordinary profiles
skip the guidance.

`CODEX_VERSION` in the Dockerfile owns the version. CI lints the Dockerfile once
and keeps a required check for each variant. Run
`python3 .github/test_select_images.py` to check the selection rules.
When changing stage dependencies, update [the stage mapping](.github/select_images.py).
For example, REA has its own tool copies and shares `full-packages` with
`full`. Changing only `REA_VERSION` needs two native builds, one per architecture.

Main compares image inputs against the source commit recorded by the last
successful catalog update. If a partial publication moved a tag away from
its catalog digest, the next push also rebuilds that variant. A fresh manual
run on `main` rebuilds all variants, including when a tag cannot be read.
Unchanged variants keep their catalog digests. The catalog commit records
the tested source even when the resulting digests stay the same.

CI runs smoke tests on native amd64 and arm64 runners.
Each native job builds one OCI archive and loads it for testing. After all
checks pass, the publisher copies those same manifests by digest and attests
the combined index. Transfers expire after one day. If an archive has expired,
start a fresh manual run on `main` to rebuild and retest before publication.

The REA test runs `rea doctor`
for Ghidra and JADX in Herdr terminals on first use and after the core stops.
It checks the skill and MCP tools through the Codex app-server and verifies
offline decompilation of a synthetic RV32 function and an Android method over SSH.
Each published tag points to one index containing both architectures.
New builds update only `latest`, `latest-full` and `latest-rea`. Existing version
and commit tags stay in place. Use [hbox v0.15.0](https://github.com/zewelor/hbox/releases/tag/v0.15.0)
or newer. Earlier clients look for the catalog in GitHub Releases and require
Node.js for first login, which the lean image no longer includes.
