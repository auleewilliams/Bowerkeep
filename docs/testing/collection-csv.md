# Collection CSV

The CSV is a snapshot for inspection and sharing. Use a verified `.bowerkeep` backup to restore a collection. The CSV omits physical copy IDs, deck IDs, deleted copies, device IDs, revision history and scan history.

Export includes the whole active inventory, even when a filter is applied on screen. Each row describes copies of one exact printing with the same finish, condition, location and commander status. Sum `quantity` to count physical copies. A commander appears separately from any ordinary copies of that printing.

## Opening the file

Open Collection, choose Settings, then tap **Export CSV**. Select **Save to Files** to inspect the snapshot or choose a sharing destination. Cancel to return to Settings without selecting a destination.

Settings handles one file action at a time. Finish or cancel the current share or restore review before starting another export or backup.

The share sheet receives a single in-memory CSV snapshot with the suggested filename `Bowerkeep Collection.csv`. Edits made after preparing it are included the next time you export. The app creates no temporary CSV file. The destination you choose may keep its own copy.

Import the file as UTF-8, with comma separators and double-quoted fields. Choose text for names, codes, collector numbers, identifiers and dates so spreadsheet software preserves them literally. Some names can include quotes or line breaks. The exporter doubles embedded quotes and encloses fields containing commas, quotes or line breaks in double quotes. Records end with CRLF. An empty collection produces only the header.

## Columns

| Column | Meaning |
| --- | --- |
| `quantity` | Number of physical copies in this group |
| `card` | Card name, including both faces where applicable |
| `set`, `set_name` | Set code and display name |
| `collector_number` | Catalogue text, including any suffix or leading zeroes |
| `finish` | `nonfoil`, `foil` or `etched` |
| `condition` | `nearMint`, `played` or `damaged` |
| `location`, `location_type` | Collection or deck name, plus `collection` or `deck` to distinguish a deck named Collection |
| `deck_number` | Number from 1 for each nonempty deck in this file, blank for Collection. Use it to distinguish decks with identical names. Numbers can change between exports. |
| `commander` | `true` or `false` for the copies in this row |
| `scryfall_id` | Lowercase Scryfall UUID of the exact printing |
| `usd`, `indicative_aud` | Per-copy USD and indicative AUD amounts for the recorded finish |
| `price_timestamp`, `price_status`, `price_source` | USD quote retrieval time, availability and provider |
| `aud_status` | Availability of the converted AUD value |
| `aud_per_usd` | AUD per USD used for conversion |
| `rate_status`, `rate_source` | Availability and provider of the exchange rate |
| `rate_effective`, `rate_timestamp` | Effective day at midnight UTC and retrieval time of the exchange rate |

## Reading prices

Amounts use a decimal point and two fractional digits. Multiply the per-copy amount by `quantity` for a line total. A blank amount means unavailable. A reported zero is written as `0.00`. Timestamps are ISO 8601 UTC with milliseconds.

`current`, `stale` and `missing` follow the [indicative value policy](../architecture/0005-indicative-values.md). An expired observation can have a usable amount. Either a stale price or a stale exchange rate makes an available AUD amount stale. A missing rate leaves any USD price intact. A provider may report no price, in which case the retrieval time can be present beside a blank amount. These are indicative retail values. No purchase offer is implied.

The file can reveal your deck names and the contents and value of your collection. Share it only with intended recipients.
