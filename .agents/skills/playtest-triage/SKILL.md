---
name: Playtest triage
description: Use when turning playtest notes, Discord !bug / !suggest cards, or a list of gameplay remarks into GitHub issues for Redline ZE. Covers dedupe, splitting, the template shape, labels, cross-references and secret hygiene.
license: GPL-3.0
---

# Playtest triage

Notes from a playtest are cheap; issues are permanent. This skill turns one into the other without filing
duplicates or inventing mechanics.

## Inputs

Typical sources: the Discord cards from `!bug` / `!suggest` (map, round number, time into round, team, class,
and a `setpos` line for bugs), a tester's chat log, or a list like the one that produced #33–#39.

Capture per item: **what happened**, **what should happen**, map (if any), and the player's own words. If the
item is a bug, the `setpos` matters — it is how the maintainer reproduces it.

## Step 1 — dedupe before writing

```
gh issue list  --repo redline-ze/ze-plugins --state all --search "knockback stun"
gh issue list  --repo redline-ze/ze-plugins --state all --limit 40
```

Also check open PRs (`gh pr list`) — a fix may already be in flight. If it is a duplicate, comment on the
existing issue with the new detail instead of filing; do not close a duplicate without a pointer to the
survivor.

## Step 2 — split by root cause, not by sentence

- One issue per mechanic or behaviour. "Stun on damage" and "Minigun knockback is weak" are one issue,
  because they are one lever.
- Split when the fix differs: "nearest sticky only" and "air boost decays while airborne" are two issues even
  though both are movement tech.
- Merge only when the same code path is involved; cross-reference with `#24`, `#35`, `#36` style links rather
  than repeating the rationale.

## Step 3 — title and labels

- `[Bug] …` for wrong behaviour, `[Idea] …` for balance/feature. This is the repo's existing convention.
- Labels: `bug` or `enhancement`. Never add `approved` / `on-hold` yourself — that is the maintainer's call.
- Title says the change, not the complaint: "Nerf the Soldier Disciplinary Action (whip) speed boost, both
  teams", not "whip is broken".

## Step 4 — body shape

Match the issue forms so the fields stay readable:

```
### The idea            (or: What happened?)
### Why?
### Which part of the server?     (Gameplay / rounds / infection | Classes and weapons | Map buttons/items | …)
### Notes for implementation
### Open questions
```

Rules that make the issue useful:

- **Quote the reporter**, then translate only where a mechanic needs naming. Never invent a mechanic, a
  number or a ConVar default.
- **Cite code when you know it**: `rlze_combat.sp:1526`, `sm_rlze_airblast_cooldown` (3.5 s default). Say
  "already exists" when it does — a request for something the plugin already does should ask whether the
  current value is enough.
- **Name the balance intent**: "keep the stun short, it is for breaking a trimp, not a lockout" is what makes
  the issue actionable later.
- **Leave uncertainty in `Open questions`**, not as a confident assertion in the body.
- Say where it came from: "From the 2026-12-12 playtest (in-game `!bug` / `!suggest`)."

## Step 5 — file and link

```
gh issue create --repo redline-ze/ze-plugins --label enhancement --title "[Idea] …" --body-file /tmp/issue.md
```

Then link each filed issue in the session's tracker (the harness has a `link_issue` action) so the thread
that produced it stays traceable.

## Secret hygiene (the repo is public)

Never paste: the Discord webhook URL, RCON details, server IPs, or player SteamIDs beyond what the Discord
card already shows. A `setpos` line is fine; an auth token is not.

## Done when

- Every note maps to an issue, a comment on an existing issue, or an explicit "already fixed in #NN" note.
- No duplicate titles, no `approved` labels, no invented mechanics.
- Each new issue has a map (if relevant), a source line, and at least one concrete open question.
