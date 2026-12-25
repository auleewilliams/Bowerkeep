# 0003 · Evidence from a single card face

## Status

Accepted for [issue #6](https://github.com/auleewilliams/Bowerkeep/issues/6).

## Context

The scanner needs to tell an absent footer from conflicting readings, keep weak signals visible and avoid combining different sides of a card. [Older frames](https://magic.wizards.com/en/news/feature/anatomy-magic-card-2006-10-21) may have a collector fraction and a copyright date. [Later frames](https://magic.wizards.com/en/news/making-magic/directors-chair-2013-2014-01-06) can carry both a set code and a language. Promo and premium marks complicate the footer.

## Decision

Parse one face of one capture at a time. Each observation has a region, face, original text and confidence. The parser excludes invalid confidence scores and never consumes image data. Keep these observations in memory only. Each field exposes its supporting observations, including disagreements.

Repeated agreement uses the lowest confidence among supporting lines. A disagreement stays unresolved even if a later observation matches one of the earlier readings. Missing and conflicting fields have no single value or confidence. Low confidence is preserved for the later recognition gate.

Normalize typographic variants and whitespace in titles. Preserve meaningful punctuation, names, accents and digits. Treat a complete collector fraction or rarity-prefixed token as evidence. Strip numeric padding for lookup and keep the original text. Confusable characters in a numeric position can supply a review hint only. Use the closing year of an explicit copyright range. Never derive a set, language or year from the title or an isolated date.

A rarity after a completed fraction belongs to that fraction when a marked set and language follow it. A second fraction still counts as independent evidence. A collector touching a separator cannot double as the set code. Read each marked language independently, including beside a fraction or at the start of a cropped artist line. Isolated language observations can contradict that language regardless of case.

Detached suffixes and split digits require review. In `004 2/269`, the final fragment alone cannot establish the collector number. A marked copyright year or year range before a complete fraction remains separate. A complete marked edition such as `40K • EN` can follow a number without extending it. Retain a standalone collector suffix such as `0099★`. When a star between a number and a language could serve either role, retain the original observation and show the base number as a review hint regardless of spacing. Malformed date ranges cannot supply a trusted year.

## Consequences

An unsupported footer can require manual selection. A stamp or star does not choose a finish. This layer never selects a printing or changes inventory. The resolver is responsible for evaluating the 0.85 threshold, rejecting conflicting or repaired evidence for automatic addition, and offering manual review.

## Alternatives considered

Concatenating all recognized text would lose the origin of each reading. Selecting the strongest observation could hide a disagreement. Replacing letters with digits throughout a title or set code could make a different printing look like an exact match.
