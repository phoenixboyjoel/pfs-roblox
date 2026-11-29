# Launch checklist — build-a-chibi

State on 2026-11-27. `[x]` means done and checked; `[ ]` means not done. Nothing is ticked on
the strength of a plan.

## H gate (release)

- [x] `bash scripts/rbx_check.sh` green
- [ ] Nightly regression, all markers. Single-player markers were seen
      (`docs/checkins/exports/playtest-build-a-chibi-2026-11-27.md`); theft, defense, lock,
      mid-action leave, late joiner and data need a second player or a published universe.
- [x] A-4 greps clean (the safety gate inside `rbx_check`)
- [x] R15 only; TextChatService
- [ ] No placeholder ids in GameConfig. Still 0: `universeId`, `placeId`, `groupId`, all 3
      passes, all 5 products, every audio id.
- [x] No stale free-model scripts in Workspace (the place is built from code only)
- [x] Asset ledger: nothing to ledger, the game uses no uploaded assets
- [ ] Three to five custom 16:9 thumbnails exist. Briefs only (`thumbnail-briefs.md`).
- [ ] Prototype Brief complete. Open: pain points of the original, competitor references,
      weekly update plan.

## QC A to G (from the pfs-roblox-studio skill) — not run as a pass

Seen in passing, not a QC result: Lighting block is the template's; two fonts in use; the new
HUD panel's chips are at least 44 px tall and text is at least 14 px; every new VFX module
declares its flash budget. Phone and 10-foot layouts were not looked at.

## Joel's three steps

- [ ] Publish once in Studio to mint the UniverseID; paste ids into `GameConfig.game`
- [ ] Upload icon, thumbnails and the raw gameplay video (3 uploads a month; a rejection burns one)
- [ ] Answer the maturity questionnaire

## Maturity questionnaire — draft answers for Joel (OG-2)

The agent drafts; only Joel submits. I have not read Roblox's current questionnaire or its
maturity-label rules, so these are answers to the questions such forms usually ask, with the
evidence from the build. Check each against the real form.

| Topic | Draft answer | Evidence |
|---|---|---|
| Violence, blood | None | no combat; theft is pick-up-and-carry |
| Romantic or sexual content | None | no such poses, emotes, wording or mechanics; a word denylist is enforced over every figure name; characters are plainly dressed toys (ADR-0003, `FigureArt.luau`) |
| Crude humor, strong language | None | all text is in `GameConfig.luau`, `Roster.luau` and the controllers |
| Gambling, simulated gambling | None | no wagering; belt parts are bought at a shown price |
| Paid random items | None in this build | the lucky roll product was removed from the catalog |
| Social links | None in-experience | the safety gate fails the build on link or platform words |
| Free-form user creation | None | figures are assembled from fixed parts; names are generated from a checked list |
| Fear, alcohol, drugs | None | |

One thing to weigh yourself: belt rolls are random, but nothing random is bought with Robux.
The x2 pass and coin packs are fixed-value. If a luck pass is ever sold, re-read the paid
random items rule first.

## Group and settings

- [ ] Throwaway group number: TODO(joel)
- [ ] `GameConfig.game.adminUserIds` reviewed (currently one id, inherited from the template)
- [ ] Thumbnail personalization on
- [ ] Devices: phone, tablet, desktop, console
