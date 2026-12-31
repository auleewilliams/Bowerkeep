# Test Bowerkeep on your iPhone

## Clone and open the project

On your MacBook, install Xcode with iOS support and open it once to finish setup. In Terminal, start in a folder where you want a fresh copy of the project.

```sh
git clone https://github.com/auleewilliams/Bowerkeep.git
cd Bowerkeep
git rev-parse --short HEAD
open apps/ios/Bowerkeep.xcodeproj
```

Keep the short commit ID for your test notes. Let Xcode resolve GRDB 7.11.1. Use an iPhone 15 or newer running iOS 18 or later and Wi-Fi for the first catalogue and price lookups.

## Sign and install

1. Open **Xcode → Settings → Apple Accounts**. Add an account, sign in with your Apple ID (Apple Account) and complete verification. A free **Personal Team** is enough for your own phone.
2. Unlock your iPhone, connect it to your MacBook with a data cable and tap **Trust** if prompted. From Xcode’s run destination menu choose **Manage Devices…**. Select your phone in [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub/) and click **Pair** if offered.
3. On the iPhone, open **Settings → Privacy & Security → Developer Mode**. Read the warning, enable it, restart, unlock and confirm. If the switch is missing, [start pairing first](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device/).
4. In Xcode’s project navigator, select the blue **Bowerkeep** project, then **Targets → Bowerkeep → Signing & Capabilities**. Click **Set Up Signing** if offered, or enable **Automatically manage signing**. Choose your team. Give this trial a unique **Bundle Identifier**, for example `com.yourname.bowerkeep.trial` with your own unique prefix. This keeps test data separate from any existing install. Keep signing edits local.
5. Select the **Bowerkeep** scheme and your **physical iPhone** in the toolbar. Click **Register** if requested, then **Product → Run** (⌘R). For signing errors, check the team and bundle ID against [Apple’s signing steps](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices/).
6. Allow camera access. **Scan** should show a live preview. If you see **Simulator**, check the destination and use Run. Debug uses a simulated scanner on the simulator and in UI tests. Release excludes it. Point away from cards and check **Collection**. On first installation the trial should be empty. If you see existing cards, stop and check your bundle ID.

[Personal Team profiles expire after seven days](https://developer.apple.com/help/account/basics/about-your-developer-account/). Run again with the same team and bundle ID to renew. Keep a private backup and leave the app installed.

**Never save, log, upload or commit scan photos.** Leave screen recording and screenshots off during scanning. Keep logs, backups and exports private. See [how Bowerkeep handles frames](camera-storage-audit.md). Simulator tests cannot prove camera accuracy on real cards.

## Try 20 English cards

Use one physical card per slot. Check each printing beforehand. Hold the phone upright under even light.

| Cards | What to check |
| --- | --- |
| 1–6 | Modern non-foils. Start with a clear footer. Include two copies of one printing if possible. |
| 7–9 | Old-frame cards. Verify the edition even if the set code is absent. |
| 10–12 | Foils. Angle the light to avoid glare. |
| 13–14 | Etched cards. Check that the recorded finish is Etched. |
| 15–16 | Borderless cards. Compare the number with the regular edition. |
| 17–18 | Promos. Check the set and any collector number suffix. |
| 19–20 | Double-faced cards. Show the front only. Verify both names on one copy. |

1. In **Scan**, tap the top-right count before presenting a card. Choose **Collection**, a default condition and **Apply**. These choices last for the session.
2. Fit one card inside the four corners with title and footer visible. Hold steady. **LOCKED** means the camera read a title. A save increases the count and briefly shows **Added** (**+1** at accessibility text sizes). Check sound and haptics with both enabled. Keep the first card still for a few more seconds. The count should stay at one.
3. When prompted, match **Non-foil**, **Foil** or **Etched**. In review, check the set, number, language, year and frame. Tapping a candidate can file it immediately. Try **View all printings** or **Search manually**. If unsure, tap **Review later** and set the card aside. Never guess.
4. Tap **Undo** after the first addition. Check the count returns to zero. Press the round shutter once to scan that card again. Use the shutter for a second identical physical copy too. Check the count first, as another press can add another copy. Continue through the pile one card at a time.
5. Tap **Done**. Check the filed count, unresolved cards and new high-value copies. Use **Review** for deferred cards. They count only after filing. **Scan again** returns to the tabs and ends the review queue after confirmation. Keep any unresolved or unreadable cards aside.
6. Check **Collection** against the pile, including each printing and finish. Expect 20 physical copies if all were identified. Reconcile any shortfall against the cards set aside. Record wrong automatic additions privately before correcting them.

## Feature checklist

- [ ] **Manual search.** In iPhone Settings → Privacy & Security → Camera, turn off Bowerkeep’s [camera access](https://support.apple.com/guide/iphone/control-access-to-hardware-features-iph168c4bbd5/ios). In Scan, try **Search manually** by **Name** and **Set and number**. Enter the collector number before the slash, including any suffix. Close without choosing. Use **Open iPhone Settings** to re-enable the camera.
- [ ] **Settings and manual add.** In **Collection → Settings**, change **Default condition** and check the **0.85** auto-add gate is read-only. Use **Collection → +** to choose a printing. Check the default, choose finish and location, and add two copies of a non-basic card to Collection.
- [ ] **Collection.** Combine search and quick chips with set, finish, condition and location via the sliders. Check matching quantities, then tap **Reset filters**. Open a group, check the artwork and edition ID, select one copy by ID and **Edit** its condition. Its neighbour should stay unchanged.
- [ ] **Decks.** Create a **New deck**. Try **Move…** and **Undo** in copy detail. Use **Move from Collection** twice to move both test copies into the deck. Tap one, then **Mark as commander**. Both should count once and the overall inventory should stay constant. Warnings for a count other than 100 and duplicate non-basics must allow **Rename** and further edits.
- [ ] **Direct scan.** In a new Scan, choose the deck from the count and file another card. Check the deck gains one. End the session and return to the tabs.
- [ ] **Value.** Tap the refresh arrow. Check source, date, finish, unit price and group total. In Settings change **High-value threshold** from A$20 to a known unit price. That price qualifies. Near Mint goes under **Check with MTG Mate**. Played and Damaged stay separate. Check that stale prices are labelled and missing ones are unavailable. Open the public buylist to check terms. Retail values are indicative, never offers. Reset to A$20.
- [ ] **Offline.** Disconnect Wi-Fi and cellular data. Reopen the app, search and move a non-commander copy. Confirm the move survives relaunch. Reconnect for new lookups.
- [ ] **Accessibility.** Try VoiceOver, largest text and Reduce Motion. Check tab order, the printing and finish spoken for Undo, four visible guide corners over light and dark surfaces and reachable file controls. See [accessibility checks](accessibility-performance.md).
- [ ] **CSV.** Choose **Collection → Settings → Export CSV → Save to Files**. Save privately. Sum `quantity` across the whole inventory, even with a filter active. Verify locations, commander flags and finish prices. [CSV](collection-csv.md) is for inspection only.

### Backup and restore

**Use the disposable trial only. Replace collection overwrites cards, decks and settings and ends the scan.** Finish reviews first. Keep your own backup outside the app. The app keeps an [internal rollback copy](../architecture/0004-verified-restore.md) in case a restore fails.

1. Note the copy and deck counts, a commander, a copy ID and your settings. Choose **Collection → Settings → Create .bowerkeep backup → Save to Files**. Use a private folder under **On My iPhone**. Check the file exists and **Last backup** shows the count.
2. Add a test copy and change a setting. Choose **Restore from backup…** and select the saved file. Check the original counts and schema, then tap **Cancel**. The extra copy and changed setting should remain.
3. For a rejection check, rename a separate plain text file with made-up contents to `invalid.bowerkeep` and select it via **Restore from backup…**. Leave the good backup untouched. Expect a verification error, no replacement option and unchanged data.
4. Select the good backup again. Confirm **Replace collection** only if the preview matches. Relaunch and verify the original counts, copy ID, deck, commander, condition and threshold. The extra copy should be gone. The backup receipt may predate this export.
5. Delete the test deck. Its cards should return to Collection with commander flags cleared. Use **Delete → Delete copy** on one test copy and confirm exactly one disappears.

## Private 200-card test for #15

Use the same commit, lighting and connection throughout. Check that its [iOS run on main](https://github.com/auleewilliams/Bowerkeep/actions/workflows/ios.yml?query=branch%3Amain) passed both full suites and compiled Release. Check the accessibility, 10,000-copy and backup results. Finish the phone checklist and backup round trip before scoring.

1. Prepare 200 English paper cards covering all seven categories above. Fix their order in advance, separating cards with the same title to avoid repeat suppression. Independently verify each Scryfall printing ID, set, number and finish. Use paper or a local file under `fixtures/private/` or `PrivateFixtures/`. From the repo root, run `git check-ignore -v fixtures/private/results.csv` with your intended path. Write only if it reports the ignore rule. Never force-add private files.
2. Create an empty test deck and choose it as the destination for a new Scan. Use one row per card. Record its number, first outcome, proposed printing or first three candidates in order, correct rank, whether it auto-added, correctness, seconds and error category. Keep these rows off GitHub.
3. Make one hands-free attempt per card. Leave all shutter taps, searches and retries for a separate session after scoring. Start a separate stopwatch when the card is physically steady inside the guide. Stop at the **first** count increase, **Added** message (**+1** at accessibility text sizes), finish prompt, printing review or explicit failure. Ignore **LOCKED**. Don’t wait for the green history row, which can appear 2.5 seconds later.
4. After 10 seconds without a response, record a timeout and a miss. Remove the card and record the first result and any candidates in their original order before choosing or undoing anything. Exclude decision time. If unsure, tap **Review later**. Wait for outstanding lookups to finish before the next card.
5. Check the first result against the expected printing. Match the short edition ID in Collection to the start of the expected ID. Use `scryfall_id` in a private CSV for the full ID if labels coincide. An unverified result is a miss. A correct printing awaiting only a finish counts for resolution.
6. Count every copy filed without a printing or finish choice as an auto-add, including late saves. A shutter tap can also trigger an automatic save, which is why it belongs outside the scored run. Count unintended duplicates as errors. A wrong auto-add stays wrong after correction.

| Measure | How to score | Pass |
| --- | --- | --- |
| Exact printing | Count each card once if automatically identified correctly or correct in the original top three. Divide by all 200. | At least 190/200 (95%) |
| Auto-add precision | Divide correct automatic additions by all automatic additions, including errors. Zero additions leaves precision unproven. | At least 99% before rounding |
| Feedback | Sort all 200 times fastest first, with timeouts last. Average the 100th and 101st times. A timeout in either position fails the target. | Median ≤ 2.5 seconds |

If a timing is lost, report the run as incomplete. Keep all 200 rows, including misses. Keep the phone model and iOS version private. Post **only aggregates** to [#15](https://github.com/auleewilliams/Bowerkeep/issues/15). Confirm that the phone meets the requirements above. Omit photos, screenshots, names, card lists, device details, logs, backups, exports and private notes.

```text
Commit ___   CI run ___   Device requirements met ___
Resolved ___/200 (___%)   Correct auto-adds ___/___ (___%)
Median ___ s   Timeouts ___   Error counts by category ___
Accessibility ___   Backup round trip ___   Other checks ___
Outcome ___   Remaining problems ___
```

If a target is missed or evidence is incomplete, leave #15 and [#23](https://github.com/auleewilliams/Bowerkeep/issues/23) open. Keep uncertain printings in review.
