# Foodie Notes data

Restaurant and food-and-drink places for the Foodie Notes Android app, cut from the
[Overture Maps Foundation](https://overturemaps.org) places theme. The app downloads the states it
needs and matches its saved places against them on the phone, to keep a pin and address that may
be kept for good.

**Only Overture data is published here.** Nothing from Google, HERE, Amazon Location or
OpenStreetMap is added or joined.

## What's in it

- `manifest.json`: the current release and one entry per state file (name, size, SHA-256).
- State files are attached to [Releases](../../releases), one release per Overture release:
  `<state>.sqlite.gz`, a gzipped SQLite database.
- Each state file has one `places` table: Overture's ID (GERS), name, latitude, longitude,
  address (street, locality, region, postcode, country), confidence and `sources`.
- Kept: places in the US whose top category is food and drink and which aren't marked closed.

## Licences and credit

Data © Overture Maps Foundation and its sources. Each record's licence depends on its source,
named in its `sources` field:

| Source | Licence |
|---|---|
| Meta, Microsoft, PinMeTo, Krick, RenderSEO, DAC, BrightQuery, Birdeye, Uberall, OpenTravel Alliance | [CDLA Permissive 2.0](LICENSE-CDLA-Permissive-2.0.txt) |
| Foursquare | [Apache 2.0](LICENSE-Apache-2.0.txt), with [NOTICE.txt](NOTICE.txt) |
| AllThePlaces | [CC0 1.0](LICENSE-CC0-1.0.txt) |
| Overture, Overture-signals (Overture's own derived values) | [CDLA Permissive 2.0](LICENSE-CDLA-Permissive-2.0.txt) |

What was changed from Overture's release is described in [NOTICE.txt](NOTICE.txt). Overture's
own attribution page: https://docs.overturemaps.org/attribution/

The data is provided as is, without warranty; it is known to contain duplicates, closed places
and errors.
