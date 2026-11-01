# assets/

`ledger.csv` is the provenance ledger: one row per Roblox asset ID used anywhere in this repo.
It is the only file in this directory that belongs in git. Raw generations (`raw/`), decimated
outputs (`out/`) and any other media are gitignored and live on Q:\PFS-Media plus the ledger row.

Pipeline, licensing rules and column meanings: `scripts/assets/README.md`.
Validate after any edit: `python3 scripts/assets/ledger.py validate`.
