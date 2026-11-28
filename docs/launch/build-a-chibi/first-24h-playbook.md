# First 24 hours — build-a-chibi

The plan for launch day, from the trend-prototype recipe. Nothing here has happened.

## Hour 0 — publish

Joel's three steps, which only the owner account can do:

1. Publish once from Studio to mint the UniverseID. Paste `universeId` and `placeId` into
   `GameConfig.game`.
2. Upload the icon, thumbnails and the 15 to 30 second raw gameplay video.
3. Answer the maturity questionnaire (OG-2). Draft answers: `launch-checklist.md`.

Then the agent: visibility PUBLIC under the throwaway group, thumbnail personalization on, one
Share Link per channel. **No ads.** Ad cohorts do not feed ranking and reset the learning
period.

## Hours 1 to 3 — watch, do not touch

- Error logs: any `error` line is a ticket.
- The sub-60-second bounce. Above about 20% means the thumbnail promises something the first
  minute does not deliver. Fix the first minute before anything else.
- `AntiExploit flag` lines against ordinary players: a rate limit is too tight
  (`hotfix-templates.md`, section 1).

## Hours 4 to 12 — one hotfix window

One publish at most, for things that break play. The likeliest for this game, since none has
been seen with real players:

- two people buying the same pad at once;
- a figure stolen while its owner is mid-rebirth;
- the mannequin panel covering something on a phone.

## Hours 12 to 24 — Experience Update

One update note of 60 characters or fewer. No major code change, no announcement push.

## Sunday evening — the T+48 h gate

From organic, Home-sourced sessions only (needs 200 to 500 first sessions):

| Result | Means |
|---|---|
| under-60-second bounce above 50%, or 5-minute survival under 30% | kill: PRIVATE, archive the branch, ten-line post-mortem |
| average session 5 minutes or more and D1 15% or more | continue: a small Plays campaign for 7 to 10 days, and a Saturday drop |

`python scripts/scorecard.py` computes the verdict from the Creator Hub export in
`docs/checkins/exports/`.

## Not in the first 24 hours

Ads, trading, the spinner, the launcher, renaming the game (renames lose search), and changing
thumbnails (leave them at least seven days).
