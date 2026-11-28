---
name: trend-prototype
description: Use for Phase 2 work — scouting a trend, writing a Prototype Brief, building a one-week prototype from games/_template, producing the store assets and launch package, and computing the 48 h / 7 d / 14–28 d gates. Encodes the playbook's weekly recipe, the table-stakes and differentiator rules, the anti-slop visual grammar, and the 2026 store-page rules.
---

# trend-prototype

One prototype per week (A-12). Mash-up or new fantasy only; never a same-prefix reskin. Every rule
below exists because a clone that copied systems and not stakes died at 7-minute sessions.

## 0. Scouting entry rule (Phase 1 feeds this)

Enter a trend only when ALL hold, else skip and log why in `docs/scout/<date>.json`:

- Original is **2–6 weeks** past its first chart appearance (breakouts peaked 46–62 days after
  their own creation; the window is "ship a mutated version with a weekly cadence", not "be first").
- No dominant second-mover yet, and no "MODDED / 999X / ADMIN PANEL" reskins (trailing-phase signal).
- A mash-up angle exists: new reward object, new physical verb + threat, second progression axis,
  or a 3–4-player co-op ritual.
- No IP hazard (A-6): no meme with an identifiable creator, no Skibidi/Labubu/anime/licensed IP.
- One hour in the original via playtest + its Discord/DevForum complaints listed; the prototype
  fixes two of them.

## 1. Weekly recipe (ET; soft-launch Friday ~3 PM)

| Day | Work | Done when |
|---|---|---|
| Mon | Prototype Brief (§2) approved by `luau-reviewer` sanity read; `git checkout -b proto/<slug>`; copy `games/_template` → `games/<slug>`; **GameConfig-only** pass: names, items, 6–9 rarity tiers, mutation + traits, prices, `SPAWN_PERIOD` ≤ 300 s, `LOCK_BASE`, offline cap, server size 4–8 | `rbx_check` green; playtest join → first purchase → income |
| Tue | The ONE differentiator as its own service in `games/<slug>/src/server/services/`; one threat that produces fail-and-recover moments; leaderstats; group perk; codes table | Nightly regression markers all `ok` |
| Wed | Juice pass (§4): reveal, popups, pulses, 3-layer SFX; Lighting + palette; phone/desktop screenshots; QC A–G from `pfs-roblox-studio` | QC A–G pass; zero Neon walls; ≤ 24 lights |
| Thu | Store assets + checks: 3–5 distinct 16:9 thumbnails (1920×1080, no text on the bottom edge), 512×512 icon, 15–30 s raw core-loop video from Studio, title + description (§6); `rbx_check`, Lune, `rbx_cloud smoke`, photosensitivity + link greps; launch package (§5) | H gate pass; `docs/launch/<slug>/` has 7 files |
| Fri | Joel's three human steps (publish once in Studio to mint the UniverseID; upload icon/thumbnails/video; answer the one-question 16+ "Content May Vary" path). Agent: `rbx_cloud settings` → visibility PUBLIC under throwaway group N, personalization on, one Share Link per channel. **No ads.** | Live; `docs/checkins/<date>-fri.md` lists the slug |
| Sun eve | **T+48 h gate** (§7) from organic Home-sourced sessions only | Kill → PRIVATE + archive branch + 10-line post-mortem appended to `pfs-roblox-studio` Learned rules. Continue → 5 credits/day Plays campaign 7–10 days uninterrupted (A-7) + small Saturday drop scheduled |
| next Fri | **T+7 d gate** (§7) | Archive / iterate one more week / recommend promotion → **OG-4** |

Capacity rule: the next prototype starts Monday regardless; at most two promoted titles in rotation.

## 2. Prototype Brief template (`docs/launch/<slug>/brief.md`)

```markdown
# <Working title> — Prototype Brief (<date>)
Fantasy (one line): "You <verb> <object> while <threat>, to <goal>."
Loop (text diagram):
  spawn (every N s) -> buy -> place in slot -> income/sec -> [lock expires] -> steal/defend ->
  deliver -> rebirth (x mult, +slots, +lock) -> back to spawn ; appointment every <=5 min
Table stakes (all must be ticked before Tuesday):
  [ ] verb+noun title            [ ] income/sec per unit on HUD   [ ] plot slots expand via rebirth
  [ ] 6-9 rarity tiers           [ ] mutation x traits stack      [ ] <=5-min appointment timer
  [ ] offline accrual            [ ] weekly fixed-day update plan [ ] milestone codes
  [ ] group-join perk            [ ] server size 4-8              [ ] leaderstats visible
THE differentiator (exactly one, from the Differentiators column):
  physical verb + threat | second progression currency gating regions | named live event |
  3-4 player co-op ritual | (trading: never at launch)
  -> <which one, in one paragraph, and the service that implements it>
Pain points of the original we fix (2): ...
IP check (A-6): creatures/names original? [ ] any character swappable? [ ] no creator-owned meme? [ ]
Name candidates (3, title rules §6): ...
Thumbnail briefs (3-5, §5): ...
First 60 seconds script:
  0-3 s sees: <hero object + threat + HUD with income 0/s>
  3-10 s does: <first tap/pickup>          10-30 s gets: <first currency popup, first item on slot>
  30-60 s: <second cycle; lock timer visible; one toast naming the next goal>
Economy table: base income per tier, mutation odds (Gold 10% x1.25, Diamond 5% x1.5, Rainbow 1% x10),
  rebirth cost ladder, theft payout as % of victim slot income/min (>= 25%)
Visual grammar: 2 named competitor references, palette (4 hex), Lighting (ClockTime, Ambient, Fog),
  StarterCharacter choice, 2 fonts
Fun-moment beats (5-7, §4) and juice budget (§4)
```

## 3. Visual Grammar Atlas (condensed; the anti-slop input)

- Thumbnail grammar: oversaturated, one hero object large and left-anchored, a face or character
  reacting, the threat visible, no text on the bottom 15 %, zero promo overlays ("NEW", "x2",
  "FREE") — mismatched metadata loses exposure. Name 2 competitor thumbnails you are echoing.
- HUD grammar: chunky rounded panels with gradient + stroke, currency pill top-left with icon,
  timers top-right, action bar bottom-centre; display font for numbers, body font for text.
- Character treatment: default R15 avatar is fine for steal/base games; if themed, one accessory.
- World: skybox and Lighting set to the mood (ClockTime 6/17/19, Fog, Ambient tinted to palette);
  Neon only on accents; three distinct zones that differ in silhouette, not just colour.
- Anti-slop tells (any one = redo): cyan/magenta/yellow default, `ClockTime=12` + no fog, one font
  everywhere, bare colour Frames, numbers that never animate, buttons with no affordable state.

## 4. Fun Moment Beats + Juice Budget

Beats (wire 5–7; each is a concrete VFX/SFX call in a controller, not a vibe):

1. Big Number Popup — every credit: currency-coloured label scales 0→1.2→1 over 0.18 s, drifts up.
2. Affordability Pulse — a button you can afford pulses its stroke at the accent colour (0.5 s).
3. Rarity Reveal — spawn flash in the tier colour + stinger per tier; ≤ 3 flashes/s, never white.
4. Lock Expiry Alarm — HUD timer turns red at 10 s, heartbeat SFX, base ring pulses.
5. Theft Moment — victim gets a toast + camera nudge; thief gets slow-mo trail + chase music layer.
6. Rebirth Flash — tier-colour vignette (not white), horn + bass hit + confetti, chat broadcast.
7. Restock Bell — appointment timer hits zero: bell + conveyor lights sweep + "NEW STOCK" toast.

Juice budget (reduced-motion setting halves all of it): screen shake ≤ 4 studs on rebirth only;
particles sparse 5 / medium 30 / dense 60 (never 100+); SFX 3 layers on big moments, 1 on clicks;
HUD pulse decay 200 ms; music 2 layers (base + chase); FOV punch +8° on rebirth, none elsewhere.

## 5. Launch package (7 files in `docs/launch/<slug>/`, 2026 rules)

1. `store-page.md` — title (§6), first sentence names genre + mechanic, 400–600 chars, feature
   bullets only for what is in the build, no links, no "Discord", no giveaway language, no codes in
   the description that promise Robux; genre set once; devices phone/tablet/desktop/console.
2. `thumbnail-briefs.md` — 3–5 distinct 16:9 briefs (hero / threat / reward / social / absurd),
   each: subject, pose, palette hex, composition, what the bottom 15 % is free of; one 512×512 icon
   brief; prompts avoid brand names, protected characters, real people.
3. `social-blurbs.md` — X (≤ 280), TikTok caption (≤ 150), Community announcement (≤ 400, the
   one-per-7-days push is reserved for Saturday), each with its own Share Link slot.
4. `hotfix-templates.md` — three `rbx_cloud smoke`/Admin snippets: raise a remote rate limit,
   disable a dev product (`NotProcessedYet`), 1-hour 2× event via `LiveOps.schedule`.
5. `first-24h-playbook.md` — hour 0 publish + Share Links; hour 1–3 watch error logs and the
   sub-60 s bounce; hour 4–12 one hotfix window; hour 12–24 Experience Update (60 chars). No ads,
   no major code change, no announcement push in the first 24 h.
6. `polisher-summary.md` — one paragraph: what shipped, what is stubbed, what Joel must do Friday.
7. `launch-checklist.md` — the H gate items, the three Joel steps, group number, GameConfig IDs
   filled, maturity answer drafted (Joel submits), thumbnails personalization on, video uploaded
   (3/month quota, no voice-over, no promo text).

## 6. Title / description rules (official, Oct 2026)

- Title names the mechanic once: `<Unique name> + <verb/mechanic keyword>`; 1–2 emojis max; no
  "[🔥NEW]" stacks, no Robux/giveaway words, no competitor prefix as the whole title; keep it
  stable (renames lose search).
- Description: first sentence = what the game is; relevant keywords once each; no keyword spam.
- Custom 16:9 thumbnail is mandatory for any Home impressions (since 2026-10-19); 2–5 active with
  personalization on; change them only with an update, then leave them ≥ 7 days.
- Video: raw gameplay only; no narration, no "50% off"-style overlays; rejected uploads burn quota.
- Maturity: the agent drafts accurate answers with evidence; only Joel submits (OG-2). Paid random
  rolls must be declared and odds shown.

## 7. Gate table (A-9; organic Home-sourced cohort only, ads excluded)

| Gate | Needs | Kill | Continue | Scale / promote |
|---|---|---|---|---|
| T+48 h | ≥ 200–500 organic first sessions | < 60 s bounce > 50 % or ≤ 5-min survival < 30 % | avg session ≥ 5 min and D1 ≥ 15 % (sim/trend) | — |
| T+7 d | organic cohort | D7 < 8 % → archive | D7 8–15 % → iterate one week | D7 ≥ 15 % and D1 ≥ 20–25 % → recommend promotion (OG-4) |
| T+14–28 d | 28-day curve | day 10–14 cliff → fix hook-to-loop with mechanical variety, not urgency | — | organic CCU holds ≥ 50 % of week 1 after any spike → double down |
| live title | 30-day trend | ≥ 60 % CCU fall over 30 d with no event planned → archive (OG-7 if trading on or group > 50K) | — | — |

Sub-60 s bounce above ~20 % means the thumbnail promises what the first minute does not deliver:
fix the first 60 s before touching anything else. `python scripts/scorecard.py` computes verdicts
from the Creator Hub export in `docs/checkins/exports/`.

## 8. What clones get wrong (each is a FAIL in the Brief review)

- ~7-minute sessions with nothing pulling players out of base: add a world event or boss mid-map
  and make theft pay ≥ 25 % of a slot's income/min, or raiding is pointless.
- Theft/raid rewards too low to justify leaving the base (Sell the Brainrot post-mortem).
- No leaderstats: nothing is visibly competitive. Leaderstats and a top-N board are table stakes.
- A tutorial instead of a goal + threat in the first 10 s; onboarding is blocking prompts only.
- Copying the skin, not the stakes: same prefix, same roster, same UI layout = non-unique demotion
  and a lawsuit magnet. Copy the loop; change the verb, the threat, or the progression axis.
- Session length chased instead of return frequency: lock expiry, restock, admin-abuse windows are
  the retention engine for this format.
- Trading at launch (dupes, no rollback tooling): off until four weekly updates have passed.
- Ads before the 48 h organic gate: ad cohorts never feed ranking and reset the learning period.
