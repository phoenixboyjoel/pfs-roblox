# Check-in templates (Tuesday and Friday, one page each)

Save as `docs/checkins/<YYYY-MM-DD>-tue.md` or `<YYYY-MM-DD>-fri.md`. Both start with the
three-line summary; nothing above it. Nothing else is sent between check-ins unless it is a P0.
Scorecard numbers come from `python scripts/scorecard.py` over the Creator Hub CSV export placed
in `docs/checkins/exports/` (DAU/retention are dashboard-only; Joel exports, the script renders).
Organic = Home-sourced cohort only; ad, share-link and search cohorts are shown but never used for
a gate verdict.

---

## Tuesday — `<date>` (72 h after Saturday update / Friday soft-launch)

**Summary**
1. What changed: `<one line>`
2. What the agent decided: `<one line>`
3. What needs Joel: `<one line, or "nothing">`

### Scorecard (one row per live or soft-launched title)

| Title (slug) | Day | CCU now / peak | Organic 1st sessions | <60 s bounce | Avg session | D1 / D7 / D28 (organic) | Qualified sessions /u | Play days /u | Spend days /u | Robux /u | Co-play days /u | HEP progress | Ad CPP / credits | Like % | Error rate |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| | | | | | | | | | | | | | | | |

Funnel at 1 / 5 / 15 / 30 min (organic, % of first sessions still present): `<title>: a / b / c / d`

### Gate verdicts (A-9)

| Title | Gate reached | Verdict | Threshold hit / missed | Action taken |
|---|---|---|---|---|
| | T+48h / T+7d / T+14–28d / live-30d | kill / continue / iterate / promote-recommend / archive | | |

### Risk flags
- Reduced-exposure banner: `<none / title>` · Moderation or Rights Manager: `<none>` · DevEx status: `<n/a>`
- Console error rate change, exploit flags from `AntiExploit`, anything the nightly regression missed.

### OG / P0 queue
- `OG-n` — `<decision needed, one line, with the recommendation>`
- `P0` — `<none>`

---

## Friday — `<date>` (pre-update, pre-soft-launch)

**Summary**
1. What changed: `<one line>`
2. What the agent decided: `<one line>`
3. What needs Joel: `<one line, or "nothing">`

### Saturday build go / no-go (per promoted title)

| Title | rbx_check | Nightly regression | Content drop (one machine / tier / trait, never a new system) | Event listed + RSVP | Thumbnails / video ready | Admin-abuse host | Verdict |
|---|---|---|---|---|---|---|---|
| | green / red | 11/11 markers | | yes / no | yes / no | Joel / guest / none | GO / NO-GO |

### This week's prototype

- Slug, fantasy in one line, loop diagram pointer (`docs/launch/<slug>/brief.md`), the ONE
  differentiator, IP check result, name chosen, thumbnails count, throwaway group number.
- Thursday checks: `rbx_check` · Lune · `rbx_cloud smoke` · photosensitivity grep · link grep · H gate.

### Next prototype's scored concept (top of the scouting backlog)

| Rank | Concept | Original + days since first chart | Mash-up angle | 2nd-mover / reskin signal | IP risk | Score |
|---|---|---|---|---|---|---|
| 1 | | | | | | |
| 2 | | | | | | |
| 3 | | | | | | |

### Budget position (OG-3 tier: `$500 / $2,000 / $10,000`)
- Spent this month: `$x` ads (`n` credits) · `$y` tools/assets · Earned Robux available for ads: `n`
- Forecast to month end vs tier: `<under / at / over>`

### Joel's exact human steps this afternoon (in order; each is one Studio/Creator Hub action)

1. [ ] Open `games/<slug>` in Studio → File → Publish to Roblox → new experience under group `<N>`
       → paste the UniverseID and PlaceID into `games/<slug>/src/shared/GameConfig.luau` (or tell the agent).
2. [ ] Creator Hub → experience → Game details: upload icon `docs/launch/<slug>/icon.png` and the
       3–5 thumbnails in `docs/launch/<slug>/thumbs/`; enable thumbnail personalization; upload
       the 15–30 s video.
3. [ ] Creator Hub → Publish settings → Content rating: answer the one question for the 16+
       "Content May Vary" path using `docs/launch/<slug>/maturity-draft.md`. Only you submit.
4. [ ] (Promoted titles only) Create the gamepasses / developer products listed in
       `docs/launch/<slug>/launch-checklist.md` and paste the IDs into GameConfig, or tell the agent.
5. [ ] (If OG-3 ad spend applies) Fund `<n>` ad credits from earned Robux or card (18+ action).
6. [ ] Reply "done" or list what you skipped; the agent flips visibility public at ~3 PM ET.

### OG / P0 queue
- `OG-n` — `<decision needed, recommendation>`
- `P0` — `<none>`
