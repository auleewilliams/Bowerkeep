# Accessibility and large collections

The [iOS workflow](../../.github/workflows/ios.yml) runs these checks in the full Debug test suites on a standard `xcode-27` runner. To reproduce them, run the workflow on the branch under test. Record its commit, Xcode version, simulator model and runtime. Download `UnitTests.xcresult` and search the accompanying `unit-tests.log` for `PERF 10,000 copies`. The log includes all three samples, the median and the budget, in seconds.

## Generating 10,000 copies

[LibraryPerformanceTests](../../apps/ios/BowerkeepTests/LibraryPerformanceTests.swift) creates a temporary on-disk SQLite database using the app's migrations and repository. It generates 2,500 numbered printings of “Héron’s Lantern” in ten sets. Each printing has four copies with the same finish and condition. The fixture cycles through all finishes and conditions. It uses generated IDs and no network, camera, personal data or imported files.

Of the first 1,000 printings, one copy of each goes into one of ten decks. Each deck starts with 100 cards, including one commander. The remaining 9,000 copies stay in Collection. This gives 3,500 groups across the two kinds of location. The test removes the database directory on exit.

## What the budgets cover

The test loads both models once, then times three passes with a monotonic clock. The median must be strictly below each limit. Setup, fixture generation and correctness assertions are outside the timed sections.

| Operation | Median limit | What is timed |
| --- | ---: | --- |
| Group inventory | 700 ms | Read and decode the grouped inventory from SQLite |
| Search Collection | 100 ms | Apply a changed query, count matching copies and read the grouped rows |
| Move in SQLite | 100 ms | Commit one move using the expected copy revision |
| Move in Collection | 1,000 ms | Commit a move and refresh the inventory and its search index |
| Reload Decks | 1,000 ms | Read the deck inventory, update available copies and compute the ten deck counts |
| Search available copies | 100 ms | Find every loose copy matching the query in the deck picker |

The three searches use numbers 2499, 2498 and 2497, mixed case, surrounding spaces, a straight apostrophe and no accent. Each must find the correct four copies. After the independent database move is reversed, the Collection model moves a single copy of printing 2499 into a deck. Its count must rise to 101 and the available count must fall to 8,999. The picker must exclude the allocated copy. Undo restores the original counts before each new pass. The final check includes tombstones and requires exactly 10,000 distinct physical IDs.

The [first simulator baseline](https://github.com/auleewilliams/Bowerkeep/actions/runs/52851263162) measured 531.45 ms for Collection search. The model had been normalizing the same catalogue fields for both the count and the list. Collection and Decks now prepare searchable fields outside the main actor for each inventory snapshot. Collection shares the filtered rows with its count. A refreshed snapshot replaces the searchable fields, even if the printing ID stays the same. Search never participates in camera recognition or chooses a printing.

These timings cover the repository and view models with local data. Network requests, image loading, frame rendering and camera feedback are outside these budgets.

## Accessibility evidence

[AccessibilityFlowTests](../../apps/ios/BowerkeepUITests/AccessibilityFlowTests.swift) uses a simulated scanner and generated collection on the iPhone simulator. It checks tab names, order, selection and target sizes, then runs XCTest audits for hit regions, descriptions and traits. It also exercises deck controls, Settings, Undo and the scan summary at the largest accessibility text size. Review the `UI-screenshots` artifact alongside the [design handoff](../design/bowerkeep-mvp/README.md).

[AccessibilityTests](../../apps/ios/BowerkeepTests/AccessibilityTests.swift) checks a minimum 4.5 to 1 contrast ratio for small text on both paper surfaces, scanner colours and primary buttons. It verifies the status bar colour scheme and that Reduce Motion removes both shutter scaling and animation.

Inspect the screenshots for wrapped controls, overlap and legibility. The accessibility tree and automated audits cannot establish how VoiceOver sounds on an iPhone. Check the spoken order, the exact copy announced by Undo and the camera experience on a real device. Keep all real-card tests private.
