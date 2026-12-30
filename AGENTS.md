# Image descriptions for hbox

When adding or removing a variant, language, runtime or toolchain, update
the affected `description` entries in the build matrix in
[image.yml](.github/workflows/image.yml) and the [README](README.md)
variant overview in the same change. The workflow publishes these
descriptions in `images.json` for hbox.

Keep descriptions short and explain when to choose each variant. Check
inherited capabilities against the [Dockerfile](Dockerfile). For derived
variants, name the base variant and describe the extra capabilities.

# Delivering changes

GitHub [requires checks on `main`](https://github.com/zewelor/codex-images/rules/30620710).
For ordinary changes, push a topic branch and open a pull request against
`main` to trigger the [image workflow](.github/workflows/image.yml).
A manual `workflow_dispatch` run can test the images, but its results
[do not satisfy required checks](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks).

Wait for `Lint Dockerfile`, `verify (lean)`, `verify (full)` and `verify (rea)`
on the latest changes before merging. If the branch falls behind `main`,
update it and wait for the checks again. Renovate runs these checks
automatically on pushes to `renovate/**`.
