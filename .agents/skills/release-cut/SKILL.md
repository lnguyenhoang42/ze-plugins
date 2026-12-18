---
name: Release cut
description: Use when cutting a Redline ZE release, bumping the version, writing release notes, or tagging vX.Y.Z. Covers the version bump, CHANGELOG, README badge and What's New, and the checks that must be green before tagging.
license: GPL-3.0
---

# Release cut

Turn `Unreleased` into a numbered release without drifting a version string. `RLZE_VERSION` is the one
source of truth; everything else points at it or must be updated to match.

## Preconditions

- Working tree clean, local `main` = `upstream/main` (`git fetch upstream && git log --oneline -1`).
- CI green on `main` (profiles, tests, pinned `spcomp64 -E`).
- You have push/tag rights on `redline-ze/ze-plugins`. If you are working from a fork: stop after the PR —
  a maintainer tags, never you.

## Step 1 — pick the number

- New plugin, new map-family support, new user-facing feature set → minor (`1.3.9 → 1.4.0`).
- Fixes, balance tweaks, docs only → patch (`1.3.9 → 1.3.10`).
- The version is a plain `x.y.z` string; `check_versions.py` does not care about the scheme, but do not skip
  numbers or reuse one that has a tag.

## Step 2 — bump the single source of truth

Edit **one** line:

```
addons/sourcemod/scripting/include/redline_ze.inc
#define RLZE_VERSION        "x.y.z"
```

Do **not** touch `myinfo.version` in the 8 plugins — they must all say `version = RLZE_VERSION`.
`check_versions.py` fails any plugin that hardcodes a literal, which is exactly the guard.

## Step 3 — CHANGELOG

- Rename `## Unreleased` content into a new `## vX.Y.Z` section at the top (keep an empty `## Unreleased`
  heading above it for the next cycle).
- Rewrite entries from commit-speak into player-facing lines, and keep the existing style: bold feature
  name, then what changed and the ConVar that controls it.
- `check_versions.py` only requires a `## vX.Y.Z` heading that matches; the content is on you.

## Step 4 — README

Three things, and only the first is checked automatically:

1. Badge: `https://img.shields.io/badge/Release-vX.Y.Z-brightgreen`.
2. `## ✨ What's New in \`vX.Y.Z\`` — bump the heading.
3. Rewrite the What's New body for the new release. This is the section players actually read; a stale body
   under a new heading is the failure mode the checker cannot see.

Search for leftovers: the previous version string should only survive in old CHANGELOG sections.
On a POSIX shell: `grep -rn "1\.3\.9" README.md addons/sourcemod/scripting/ | grep -v CHANGELOG`.

## Step 5 — verify

```
python3 tools/check_versions.py        # must print "Versions consistent."
python3 tools/validate_profiles.py
python3 -m unittest discover -s tools -p 'test_*.py'
```

If `check_versions.py` lists a plugin, open it: the `myinfo` block still has a literal instead of
`RLZE_VERSION`. Fix the pattern, do not add a second exception.

## Step 6 — ship

1. Commit `release: vX.Y.Z`, open a PR against `main`, get CI green.
2. Merge. **Tag only after the merge**, from `main`:
   `git tag vX.Y.Z && git push origin vX.Y.Z`. The CI release job triggers on `v*` and publishes
   `redline-ze-plugins.zip` (plugins + map profiles + `feedback.example.cfg`).
3. Deploy with the `deploy-vps` skill, then run `RELEASE_TEST.md` end to end and record the sign-off there.

## Do not

- Edit the version in 8 files "for safety" — that is the drift this release flow exists to prevent.
- Tag from a feature branch, or re-tag a version that already exists.
- Fold deploy or the manual test into the same commit; they are separate steps with their own checks.
