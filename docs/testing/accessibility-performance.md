# Accessibility and large collections

The [iOS workflow](../../.github/workflows/ios.yml) runs these checks in the full Debug test suites on a standard `xcode-27` runner. To reproduce them, run the workflow on the branch under test. Record its commit, Xcode version, simulator model and runtime. Download `UnitTests.xcresult` and search the accompanying `unit-tests.log` for `PERF 10,000 copies`. The log includes all three samples, the median and the budget, in seconds.

## Generating 10,000 copies

[LibraryPerformanceTests](../../apps/ios/BowerkeepTests/LibraryPerformanceTests.swift) creates a temporary on-disk SQLite database using the app's migrations and repository. It generates 2,500 numbered printings of “Héron’s Lantern” in ten sets. Each printing has four copies with the same finish and condition. The fixture cycles through all finishes and conditions. It uses generated IDs and no network, camera, personal data or imported files.

Of the first 1,000 printings, one copy of each goes into one of ten decks. Each deck starts with 100 cards, including one commander. The remaining 9,000 copies stay in Collection. This gives 3,500 groups across the two kinds of location. The test removes the database directory on exit.

The fixture stores one synthetic US$20 quote for the owned finish of each printing. The fixed conversion rate is A$1.50 per US dollar. The Collection and Decks models use the app’s valuation service to read these values from SQLite. Both transports are stubs. Any request fails the benchmark.

## What the budgets cover

The test loads both models once, then times three passes with a monotonic clock. The median must be strictly below each limit. Setup, fixture generation and correctness assertions are outside the timed sections.

| Operation | Median limit | What is timed |
| --- | ---: | --- |
| Group inventory | 700 ms | Read and decode the grouped inventory from SQLite |
| Search Collection | 100 ms | Apply a changed query, count matching copies and read the grouped rows |
| Move in SQLite | 100 ms | Commit one move using the expected copy revision |
| Move in Collection | 1,000 ms | Commit a move and refresh the list, search index and cached prices |
| Move from card detail | 1,000 ms | Move the selected copy and refresh its details and the list until editing is available again |
| Reload Decks | 1,000 ms | Read the deck inventory, update available copies and calculate counts and cached values for ten decks |
| Search available copies | 100 ms | Find every loose copy matching the query in the deck picker |

The Collection queries use numbers 2499, 2498 and 2497, mixed case, surrounding spaces, a straight apostrophe and no accent. Each must find the four copies of the requested printing. After reversing the independent database move, the Collection model moves one copy of printing 2499 into a deck. The deck must have 101 cards worth A$3,030 in total, with 8,999 copies remaining available. The deck picker must find three available copies of 2499 and four each of 2498 and 2497.

After Undo, the test repeats the move from the card detail screen. It checks the selected ID, revision, location, A$30 unit value and ability to undo. Undo must restore both location counts. The final query includes tombstones and must return exactly 10,000 distinct physical IDs.

## Measurements

These are medians in milliseconds from Debug builds on the iPhone 17 simulator with iOS 27.2 and Xcode 27.2. The first two runs used the same inventory without a valuation service. The last two included cached prices and the full detail move. Both priced runs met all seven budgets. Shared runner speeds vary, so compare the search results from the first two columns to see the effect of indexing.

| Operation | [Before indexing](https://github.com/auleewilliams/Bowerkeep/actions/runs/52851263162) | [After indexing](https://github.com/auleewilliams/Bowerkeep/actions/runs/52867017855) | [With cached values](https://github.com/auleewilliams/Bowerkeep/actions/runs/52874919575) | [With cached values, repeat](https://github.com/auleewilliams/Bowerkeep/actions/runs/52881729295) |
| --- | ---: | ---: | ---: | ---: |
| Group inventory | 146.84 | 149.58 | 142.67 | 98.61 |
| Search Collection | 531.45 | 11.44 | 8.77 | 6.29 |
| Move in SQLite | 4.39 | 4.35 | 4.75 | 2.40 |
| Move in Collection | 160.22 | 243.34 | 216.44 | 172.74 |
| Move from card detail | Unmeasured | Unmeasured | 519.72 | 359.14 |
| Reload Decks | 229.02 | 383.23 | 336.55 | 260.68 |
| Search available copies | Unmeasured | 16.57 | 12.56 | 9.76 |

The baseline and first priced runs also exposed accessibility failures. The repeat passed all 400 unit tests and 42 UI tests, including the scanner regressions. [PR #43](https://github.com/auleewilliams/Bowerkeep/pull/43) records the fixes.

Collection and Decks now prepare normalized text off the main actor at each inventory refresh. The extra work increased reload times in the first comparison. Both remained below one second and search fell below 100 ms. Collection shares the filtered rows with its count. A new snapshot replaces the searchable fields, even if the printing ID stays the same. Search never participates in camera recognition or chooses a printing.

The timings cover the repository and view models. Network requests, image loading, frame rendering and camera feedback are outside the budgets. See the unit log for the seven medians on the commit under test.

## Accessibility evidence

[AccessibilityFlowTests](../../apps/ios/BowerkeepUITests/AccessibilityFlowTests.swift) uses a simulated scanner and generated collection on the iPhone simulator. It checks tab names, order, selection and target sizes, then runs XCTest audits for hit regions, descriptions and traits. It checks both Undo controls and exercises deck controls, Settings and the scan summary at the largest accessibility text size. Compare the `UI-screenshots` artifact with the [design handoff](../design/bowerkeep-mvp/README.md).

[AccessibilityTests](../../apps/ios/BowerkeepTests/AccessibilityTests.swift) checks a minimum 4.5 to 1 contrast ratio for small text on paper, the scanner and primary buttons. It models a bright camera preview by compositing the scanner background and caption over white in linear light. It also verifies the status bar colour scheme and that Reduce Motion removes both shutter scaling and animation.

The screenshots use only made-up simulator data. Compare [Scan at standard text size](../screenshots/issue-14-accessibility/scan-with-tally.png) with [Scan at the largest size](../screenshots/issue-14-accessibility/large-text-scan.png). The finish and confidence should remain legible and all four guide corners should be visible. At larger sizes the persistent Undo icon stays beside the shutter.

Inspect the [Collection filters](../screenshots/issue-14-accessibility/collection.png), [scan summary](../screenshots/issue-14-accessibility/scan-summary-at-largest-text.png), [deck controls](../screenshots/issue-14-accessibility/deck-actions-at-largest-text.png) and [file actions](../screenshots/issue-14-accessibility/file-actions-at-largest-text.png) for wrapped controls, overlap and legibility.

The accessibility tree and automated audits cannot establish how VoiceOver sounds on an iPhone. On a device, check the spoken order and the exact printing announced by Undo. Try scanning over light and dark surfaces at both text sizes. Keep all real-card tests private.
