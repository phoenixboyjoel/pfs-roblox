# Build a Chibi (working title) — Prototype Brief (2026-11-27)

Decisions and the A-6 exception behind this brief: `docs/decisions/ADR-0003-build-a-chibi-style-exception.md`.

Fantasy (one line): "You grab figure parts off a shared belt while rivals eye your shelf, to build
and show off the best collection."

Loop (text diagram):

    part rolls onto belt (every 20 s) -> buy -> mounts on your mannequin (Head / Body / Legs)
      -> third part completes a figure -> stands on a pedestal -> income/sec
      -> [lock expires] -> steal/defend finished figures -> deliver
      -> rebirth (x mult, +pedestals, +lock) -> back to the belt ; restock every 5 min

Scoring: Perfect (three parts of one character) x3 and an index entry; Duo (two match) x1.5;
Mashup (all different) x1 with a name built from the three parts. 12 characters, 1,728 figures.

Table stakes:

    [x] verb+noun title (working)   [x] income/sec per unit on HUD   [x] plot slots expand via rebirth
    [x] 6-9 rarity tiers (7)        [x] mutation x traits stack      [x] <=5-min appointment timer
    [x] offline accrual             [ ] weekly fixed-day update plan [x] milestone codes (template WELCOME)
    [x] group-join perk (template)  [x] server size 4-8 (6)          [x] leaderstats visible

The weekly plan is not done. Leaderstats (Figures, Rebirths, Coins) were seen updating in
Studio. Offline accrual, codes and the group perk come from the template unchanged and have not
been re-verified in Studio for this game.

THE differentiator (exactly one): **physical verb + threat.** Parts are physical objects you
fetch and stack; nobody else in the "build a character" trend has a parts line. The threat is the
template's theft on finished figures. Implemented by `AssemblyService`.

Pain points of the original we fix (2): **not established.** The recipe asks for one hour in the
original plus its Discord/DevForum complaints. Neither was done; only the rivals' store
descriptions were read. This box must be filled before the Brief counts as passed.

IP check (A-6, with the ADR-0003 exception for style):

    characters/names original? [x]   any character swappable? [x]   no creator-owned meme? [x]

Name candidates (3, title rules §6) — TODO(joel), yours to pick or replace:

1. Build a Chibi!
2. Figure Factory
3. Build a Figure!

Not usable: anything containing "waifu" or "anime" (ADR-0003), and anything close to *Build An
Anime Girl* / *Build An Anime Character* (Roblox bans metadata confusingly similar to another
creator's).

Thumbnail briefs (3-5, §5): `thumbnail-briefs.md`, five briefs and an icon brief. No image
exists and no competitor thumbnails were looked at.

First 60 seconds script:

    0-3 s sees:   own plot, a mannequin already wearing a starter head and body, HUD income 0/s
    3-10 s does:  walks to the Parts Line, buys the cheapest legs (25 of the 75 starting Coins)
    10-30 s gets: figure completes, lands on pedestal 1, first income popup
    30-60 s:      second figure started; lock timer visible; goal toast

The belt always carries a floor: one un-mutated part of the cheapest character per slot type (25
each). So the starter figure can always be finished, and the 75 Coins a rebirth resets you to
always buy a whole figure. This script is the design, not an observation: it has not been played.

Economy table: per-part income and price reuse the template's 12-step ladder (1/s for 25 up to
2,500/s for 1.2M), so a Mashup earns and costs three template items and a Perfect earns three
times that. Mutation odds are core defaults. Rebirth ladder is the template's. Theft pays the
thief the figure itself. None of this is tuned.

Visual grammar: palette and Lighting are the template's; no competitor references named. The
characters are no longer grey boxes: `FigureArt.luau` builds all twelve from primitives (hair,
hats, outfits, shoes, faces), about 28 parts a figure, with no uploaded assets. Whether that is
good enough to publish, or meshes are needed, is Joel's call after seeing it.

Fun-moment beats and juice budget: the template's beats (rarity reveal, restock bell, theft,
rebirth) plus three new ones: parts ride a lane out of the dispenser, a tint on each mounted
part, and a completion banner with a tier-colored burst (30 / 12 / 5 particles for Perfect /
Duo / Mashup; at most 2 flashes a second). Every sound id is still 0, so all of it is silent.

## Stage 2, only after the T+7 d gate

Server-wide giant figure everyone donates parts to; gallery visits and showdowns; seasonal sets
through LiveOps; spinner and launcher as timed events; trading; a standalone off-Roblox game.
