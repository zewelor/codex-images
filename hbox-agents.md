# Working in hbox

Follow the project's AGENTS.md and documented workflow. Keep deliverables in
`/sandbox/work`. With a Git base, hbox collects tracked changes and non-ignored
new files from disk. Disk contents take precedence over staged versions.
If the final tree matches the base, hbox creates no review ref even if you
made commits. Otherwise it preserves your commits. Without a Git base at launch,
the archive includes hidden and ignored files and Git metadata. It records
symlinks without following them and may omit special files. Keep scratch
files outside the workspace. Supplied files in `/sandbox/inputs` aren't collected.

Check manifests, lockfiles and version files for required versions. Compare
with `command -v TOOL`, `TOOL --version` and `uname -m`. Reuse matching tools
and cached dependencies. Images with Docker include only the CLI and plugins.
Don't assume a daemon is available.

- Use `/usr/local/bin/uv` for Python downloads when compatible with project
  pins. Network rules can depend on the executable path.
- For a missing public CLI, check `command -v mise` (normally on full and rea).
  If available, check `mise ls --installed`. Reuse installed versions after
  reconnecting without reinstalling. For example, if shfmt 3.12.0 is missing,
  try `mise install shfmt@3.12.0`. Verify with
  `mise exec shfmt@3.12.0 -- shfmt --version`, then put the project command
  after `--`. Use the project's pin without editing the repo.
  Without mise, use a verified offline tool or report the missing version.

Network access varies. If npm is available, use `--no-audit` for installs.
Keep TLS and integrity checks enabled. For npm certificate errors, check
whether `NODE_EXTRA_CA_CERTS` points to a readable file.

If blocked, continue unaffected work. Retry only when conditions change.
For failed downloads, resolve the client path in the failing environment.
For npm under `mise exec`, keep the same mise arguments and replace the
command after `--` with `node -p process.execPath`.
Report the client path, dependency and version,
sanitized command, destination host, error or HTTP status and affected check.
Omit credentials, signed URLs and private names.
Distinguish TLS failures from access denials and say what would unblock the check.

Run the project's relevant checks, inspect the final changes and report
results, skipped checks and remaining blockers.
