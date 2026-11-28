# Polisher summary — build-a-chibi (2026-11-27)

**What is built.** The full loop on the template: parts ride out of a dispenser hub to eight
pads, a bought part mounts on the mannequin in your plot, the third part completes a figure
that stands on a pedestal and earns, and figures can be stolen, locked and rebirthed like any
template item. Perfect, Duo and Mashup scoring with a banner and a world effect on completion.
A HUD panel shows the mannequin and the collection count and lets you remove a mounted part
for half its price. Leaderstats. Twelve characters drawn in code from primitives (hair, hats,
outfits, shoes), so there are no assets to upload. Guards against getting stuck: a price floor
on the belt, a reserve check when nothing is earning, and cleanup of parts whose character has
left the roster.

**What is stubbed or missing.** All sound (every audio id is 0, so the game is silent). Every
product and pass id is 0. The paid lucky roll is out of the catalog because there is no odds
panel. No world event or mid-map draw beyond the 5-minute restock. No weekly update plan. The
brief's "pain points of the original" box is empty because the rivals were not played.

**What has not been seen working.** Theft, lock expiry, a late joiner and a mid-carry leave
(all need a second player). Saving across sessions (needs a published universe). Phone layout
and reduced motion. How it feels: an agent drove it, a person has not played it.

**What Joel must do.** Play it. Then, if it is worth shipping: pick the title; replace the
placeholder names and copy marked `TODO(joel)`; decide whether code-built characters are
good enough to publish or meshes are needed; create the products and paste their ids; supply
sound; and the three publish-day steps in `first-24h-playbook.md`.
