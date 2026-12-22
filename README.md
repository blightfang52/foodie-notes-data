# Foodie Notes data

Restaurant and food-and-drink places for the Foodie Notes Android app, cut from the
[Overture Maps Foundation](https://overturemaps.org) places theme. The app downloads the states it
needs and matches its saved places against them on the phone, to keep a pin and address that may
be kept for good.

Chains' opening hours, from [All The Places](https://www.alltheplaces.xyz), are here too, in files of
their own ([below](#chains-opening-hours)).

**Only Overture's and All The Places' data is published here**, and the two aren't joined. Nothing
from Google, HERE, Amazon Location or OpenStreetMap is added.

## What's in it

- `manifest.json`: the current release and one entry per state file (name, size, SHA-256).
- State files are attached to [Releases](../../releases), one release per Overture release:
  `<state>.sqlite.gz`, a gzipped SQLite database.
- Each state file has a `places` table: Overture's ID (GERS), name, latitude, longitude,
  address (street, locality, region, postcode, country), confidence, `sources` and Overture's
  category (`taxonomy.primary`, since format 2; older files have no category column), and
  `added` (since format 3): the Overture release date the place first appeared in, empty for
  places already in 2026-10-21.0. A new ID with the same name within about 300 m of a known place
  keeps that place's date. Places from Foursquare that first appeared in 2026-12-16.0 have none
  either: Overture changed its Foursquare filter then, so most aren't new.
- `seen.parquet`, attached to each release since format 3: every place's ID, name key, position
  and `added`, for the next release to carry the dates on.
- And a `closed` table (since December 2026): ID, name, latitude and longitude of the places
  Overture marks closed. The app never shows them; it hides OpenStreetMap places that match one.
- Kept: places in the US whose top category is food and drink.

## Updates

A [daily job](.github/workflows/update.yml) checks Overture's catalogue at 22:00 UTC. When Overture publishes
a new release, including a patch, the job cuts every state again with
[tools/update.ps1](tools/update.ps1) and checks the result:

- no state is missing;
- each state's place count is within 20–25% of the last release;
- every checksum matches;
- no record lacks an ID, name or position;
- no new data source appears whose licence isn't listed below.

If every check passes, it publishes the files as a new release, then updates `manifest.json`. If a
check fails, it publishes nothing and the last release stays live. A release whose jump was checked by hand and
is real gets its own limits in `update.ps1` (`checkedJumps`).

After a change to what the files hold, the job can be run by hand with "recut": it cuts the same
Overture release again and publishes it as `<release>-r2` (then `-r3`…), so the app downloads it
again. `manifest.json`'s `release` is that name; `overture` is the Overture release it's from.

To cut by hand, use [tools/cut-states.ps1](tools/cut-states.ps1). It needs the DuckDB CLI and
sqlite3.

## Chains' opening hours

- `chain-hours.json`: like `manifest.json`, for the chain hours files: the release, the All The Places
  run it's from (`run`), and one entry per state.
- The files are on releases named `chains-<date>`: `<state>.sqlite.gz`, with one `places` table: name,
  brand (when it's different), latitude, longitude and hours (as OpenStreetMap writes `opening_hours`).
- Kept: US restaurants, cafes, bars, bakeries and the like whose hours the chain's own site gives.

All The Places crawls the chains' sites about weekly. A [job](.github/workflows/chain-hours.yml) looks
for a new run on Tuesdays and Fridays and cuts it with [tools/chain-hours.mjs](tools/chain-hours.mjs).
Runs made within a week before a holiday (or over one) are skipped, as many sites give the coming
week's hours; so are runs much smaller than usual. Nothing is published if a state is missing or has
40% fewer or 70% more places than last time, or if all of them together have 20% fewer or 30% more.
The newest two chain releases are kept.

## Licences and credit

Data © Overture Maps Foundation and its sources. Each record's licence depends on its source,
named in its `sources` field:

| Source | Licence |
|---|---|
| Meta, Microsoft, PinMeTo, Krick, RenderSEO, DAC, BrightQuery, Birdeye, Uberall, OpenTravel Alliance | [CDLA Permissive 2.0](LICENSE-CDLA-Permissive-2.0.txt) |
| Foursquare | [Apache 2.0](LICENSE-Apache-2.0.txt), with [NOTICE.txt](NOTICE.txt) |
| AllThePlaces | [CC0 1.0](LICENSE-CC0-1.0.txt) |
| Overture, Overture-signals (Overture's own derived values) | [CDLA Permissive 2.0](LICENSE-CDLA-Permissive-2.0.txt) |

The chain hours files are from All The Places, under [CC0 1.0](LICENSE-CC0-1.0.txt).

What was changed from Overture's release is described in [NOTICE.txt](NOTICE.txt). Overture's
own attribution page: https://docs.overturemaps.org/attribution/

The data is provided as is, without warranty; it is known to contain duplicates, closed places
and errors.
