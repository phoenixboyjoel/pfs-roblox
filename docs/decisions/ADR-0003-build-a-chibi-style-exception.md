# ADR-0003 — build-a-chibi: an A-6 exception for style, and where the prototype lives

Date: 2026-11-27 · Status: accepted (owner decisions, recorded by the agent) · Scope: `games/build-a-chibi` only

## Context

Joel saw the trailer for a Steam tidying sim in which the player assembles collectible figures
from scattered parts, and asked for the idea reworked for Roblox with a conveyor, under the banner
"BUILD A WAIFU!". Three things in this repo and on the platform stood in the way:

- Rule A-6 in `CLAUDE.md` lists "anime" among the things a roster must never use, and
  `.claude/skills/trend-prototype/SKILL.md` §0 lists it as an IP hazard. Exceptions are an owner
  gate (OG-5).
- Roblox's Community Standards prohibit "sexualized avatar bodies, assets, and clothes" and
  "romantic or flirtatious gestures, content, or communication". The source material is pin-up
  styled, and "waifu" is a romance word.
- The studio's last collector in this style (Steal a Senpai) reached about 16K lines on
  placeholder art, was rebranded once for moderation, and never shipped.

Market check on 2026-11-27 (Roblox search and games API): *Build An Anime Character* (created
2026-10-04, 13.2M visits, about 3,700 playing) and *Build An Anime Girl* (created 2026-11-03,
about 560 playing) are live. Both describe themselves as spin-and-draft table battles; neither
has a physical parts line. Experiences with "waifu" in the title are live and rated for all
ages, which shows current practice, not policy.

## Decision

Joel decided all four on 2026-11-27:

1. **Ambition:** a prototype on this repo's template first; scale only if it passes the T+7 d
   gate.
2. **Core verb:** a conveyor factory. A three-reel spinner and a launcher were considered and
   deferred to stage 2.
3. **Figure look:** chibi toy figurines.
4. **Name and rule:** the game keeps the style with an original cast, under a Roblox title
   **without** "waifu". The "BUILD A WAIFU!" name is kept for clips and any off-Roblox version.

Decision 4 is an **OG-5 exception to A-6, for style only**: `games/build-a-chibi` may use the
style A-6 names. Everything else in A-6 stands: original characters with original names, no
licensed or look-alike character, and the roster must survive swapping any single character.

Consequences the agent applies:

- The words "waifu" and "anime" appear in no string that reaches the client, and in no title,
  description or thumbnail brief for the Roblox page.
- No romance or flirt content anywhere: no such poses, emotes, wording, or affection mechanics.
  A word denylist (`games/build-a-chibi/src/server/services/NameDenylist.luau`, server-only so
  the words themselves never replicate) is enforced by the Lune spec over all 1,728 figure
  names and by a BuildHealth blocker at boot.
- Figures are framed as collectible toys. Proportions and outfits stay non-sexualized.
- Nothing is taken from the Steam game but the verb: no names, characters, art, levels or look.
- **Where it lives:** `games/build-a-chibi` on branch `proto/build-a-chibi`, per this repo's
  workflow. The studio-wide convention (`projects/_proto-<slug>`) says otherwise; this repo's
  rule wins for Roblox prototypes because they depend on `packages/core` and `scripts/`.

## What this does not decide

- The final title, product names and prices, and the maturity questionnaire answers (owner gates).
- Whether a standalone "BUILD A WAIFU!" exists off Roblox.
- Any change to A-6 for other games. The exception is scoped to this slug.

## How we will know we were wrong

- A moderation action, a reduced-exposure banner, or a maturity label that cuts reach on this
  title (P0: stop and tell Joel).
- The T+48 h or T+7 d gate fails (`.claude/skills/trend-prototype/SKILL.md` §7): archive.
- Joel plays the greybox and snapping a figure together is not fun: stop before any art.

## Not verified when this was written

- How the two live rivals actually play; only their store descriptions were read.
- Roblox's maturity labels and Restricted Content Policy (not read), and whether a free spin
  counts as "simulated gambling" (the Community Standards do not define it).
- `00-Roblox-AI-Studio-Playbook.md`, which `CLAUDE.md` cites for A-1…A-18, was not found on disk.
