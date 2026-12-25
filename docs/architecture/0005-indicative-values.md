# 0005 · Indicative AUD values

## Status

Accepted for [issue #4](https://github.com/auleewilliams/Bowerkeep/issues/4).

## Context

A high-value alert depends on the price of a single physical copy in its actual finish. Scryfall can have a quote for one finish while another is unpriced. The USD price and the exchange rate can expire or become unavailable independently. A scan may need all finish prices before the user owns that printing.

## Decision

Use the existing SQLite price and rate tables. Key each USD price by Scryfall printing ID and finish. Non-foil maps to `usd`, foil to `usd_foil` and etched to `usd_etched`. Parse the decimal strings directly into integer cents. An explicit null records a missing price and a retrieval date. Invalid or omitted fields leave the previous quote untouched. Never substitute another finish.

The [Frankfurter provider API](https://frankfurter.dev/#rates-by-provider) supplies the ECB USD-to-AUD pair at `/v2/providers/ecb/rate/usd/aud`. Keep the rate as a positive decimal and retain its effective day in UTC separately from its retrieval time. Reject reversed pairs, invalid dates, future observations and dates older than the cached observation. Weekends and holidays can have an earlier effective day.

Multiply USD cents by AUD per USD in decimal arithmetic. Round once to the nearest cent, with half cents rounded up. An invalid or overflowing conversion produces no AUD amount. The resulting snapshot carries the price, rate, both sources, both retrieval times and any refresh problems. Screens must label these amounts as indicative retail values. MTG Mate makes no offer through Bowerkeep.

Share the [catalogue request queue](0002-catalogue-cache.md) across pricing and identification. Save supported finish prices alongside the validated printing in the same transaction. Cache both prices and rates for 24 hours from retrieval. An explicit refresh can use an expensive network and respects these cache lifetimes. Automatically check for stale data at device launch, skip expensive networks and also disallow expensive connections on the requests themselves.

Use a separate age check for the ECB observation. Allow the current UTC day and five preceding days to cover a long weekend. Show older observations as stale even after a successful request. The daily request interval still applies. A device clock adjustment can make a cached retrieval time lie in the future. Refresh those inputs, apply valid quotes in transaction order and compare exchange rates by effective day. Read both inputs from one committed snapshot.

## Consequences

Only distinct printings with missing or expired observations for active copies need requests. A scan can scope a refresh to candidates before adding a copy. A network failure preserves cached values and their timestamps. Completed pages survive a later outage. A malformed page marks its own printings and lets the next page refresh. An outage or rate limit stops further Scryfall requests. A valid response with no price stays visibly unpriced until the next refresh.

## Alternatives considered

Storing converted totals would obscure the rate and require rewriting every value when rates change. A per-copy price fetch would repeat identical requests. The default Frankfurter endpoint blends providers and would lose the requested ECB provenance.
