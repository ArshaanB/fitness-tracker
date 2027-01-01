---
name: verify
description: Verify a change to the fitness-tracker iOS app by running the tests, building it, trying the change in a simulator, checking screenshots and running a code review, then merge its pull request if everything passes. Use after every bug fix, feature or UI/UX change in this repo, before calling the work done or merging.
---

# Verify

Work through the steps in order. If a check fails, don't merge: finish the checks that can still run, then go to step 6.
After any fix, start again from step 1.
If nothing that ships in the app changed (docs, comments, this skill), say so and skip steps 2 to 4. If only docs changed, skip step 5 too.

Run everything from the root of the checkout you changed. Shell variables don't carry over between calls, so start each block with:

```bash
cd "$(git rev-parse --show-toplevel)"; SIM="verify-$(basename "$PWD")"
```

**Never touch:** `data/strong_workouts.csv` if it already exists (it is Arshaan's real, gitignored export), or any simulator other than `$SIM`. Other sessions may be using them.

## 1. Tests

```bash
(cd FitnessKit && swift test --force-resolved-versions)
```

Changed logic needs a test that fails without the change. Logic in `FitnessKit/` goes in `FitnessKit/Tests/`. `App/` has no test target, so cover it in step 3, or move pure logic into FitnessKit if that fits.

The flag stops the run from rewriting `Package.resolved`. Run this before step 2: `RealExportTests` skips when the export is missing but fails on the sample CSV.

## 2. Build

The build fails without `data/strong_workouts.csv`, although `project.yml` calls it optional. Fill in the sample only when it is missing, and remove it afterwards:

```bash
MADE=; [ -e data/strong_workouts.csv ] || { mkdir -p data; cp .claude/skills/verify/sample_workouts.csv data/strong_workouts.csv; MADE=1; }
(cd App && xcodegen generate -q && xcodebuild -project FitnessTracker.xcodeproj -scheme FitnessTracker \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath ../build/verify \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO -quiet build); RC=$?
[ -z "$MADE" ] || rm data/strong_workouts.csv
echo "build exit: $RC"
```

The signing flags sign locally, without an Apple account. With signing off, the App Group is missing and the widget gets no data.

Takes a few minutes the first time. Anything but `build exit: 0` is a failure.

## 3. Try the change

At most two simulators may be booted on the Mac at a time ("iOS testing" in `CLAUDE.md`). This block stops without booting if two others are running:

```bash
OTHERS=$(xcrun simctl list devices booted | grep -F "(Booted)" | grep -vF " $SIM (")
[ "$(printf %s "$OTHERS" | grep -c .)" -lt 2 ] || { echo "Not booting, already running: $OTHERS"; exit 1; }
xcrun simctl list devices | grep -qF "$SIM (" || xcrun simctl create "$SIM" "iPhone 17 Pro"
xcrun simctl bootstatus "$SIM" -b
xcrun simctl install "$SIM" build/verify/Build/Products/Debug-iphonesimulator/FitnessTracker.app
SIMCTL_CHILD_SEED_CSV=1 SIMCTL_CHILD_UITAB=history \
  xcrun simctl launch --terminate-running-process "$SIM" com.arshaanbhimani.fitnesstracker
```

If it stops, do step 5 meanwhile and try again every few minutes. If the same two are still running after about 30 minutes, tell Arshaan their names and ask. Don't shut them down yourself.

Use the changed feature the way a person would. For a bug, repeat the exact steps that used to break it. Tap and type with the iOS Simulator tools if you have them, always passing `$SIM` as the device. Otherwise use the launch hooks, each prefixed `SIMCTL_CHILD_`:

| Hook | Effect |
|---|---|
| `SEED_CSV=1` | imports the bundled CSV if the app has no workouts |
| `UITAB=history\|workout\|exercises\|profile` | opens that tab |
| `OPEN_WORKOUT=latest`, `EDIT_WORKOUT=latest` | opens or edits the newest workout (with `UITAB=history`) |
| `OPEN_EXERCISE="Bench Press"` | opens that exercise (with `UITAB=exercises`) |
| `START_WORKOUT=1` | starts a workout and completes a set (with `UITAB=workout`) |
| `SHOW_FINISH=1`, `AUTO_FINISH=1` | opens the finish sheet, or finishes the workout |
| `SKIP_NOTIF=1` | skips the notification prompt, which covers the screen |

If no hook or tool can reach the change, say so in step 6. Don't imply it was tried.

## 4. Look at it

Screenshot every changed screen plus one nearby screen, then open each image and look at it. Check for clipped or overlapping text, wrong numbers and missing states, and compare with `DESIGN.md`. The app is light mode only. On a new simulator an Apple system banner may cover the first shot; take it again.

```bash
sleep 5; mkdir -p build/verify/shots; xcrun simctl io "$SIM" screenshot build/verify/shots/NAME.png
```

Once you have the screenshots, or as soon as you stop to fix something or wait for an answer, shut the simulator down so other sessions can use theirs. Step 3 boots it again if you need it:

```bash
xcrun simctl shutdown "$SIM"
```

## 5. Code review

Run the `code-review` skill with `high` as its argument, on this change only. Handle the findings as the "Code review" section of `CLAUDE.md` says. That skill doesn't rate findings P0 or P1, so rate them yourself: P0 is a crash, lost or wrong workout data, or an unusable app; P1 is a feature that doesn't work properly in normal use.

Don't fix them yet. Step 6 says what to do with them.

## 6. Clean up, then merge or ask

Delete the simulator even if the run failed or is being paused or abandoned:

```bash
xcrun simctl delete "$SIM"
```

Only count P0s and P1s this change caused, and leave out any Arshaan has already accepted. A step that couldn't be run, or a visible change that couldn't be tried, counts as a failed check. Steps skipped under the rule at the top don't.

**Everything passed and there is no valid P0 or P1:** open a pull request if there isn't one, and merge it without waiting for Arshaan. First check that everything is pushed, that the PR's latest commit is the one you checked, and that it includes the latest `main`. If `main` has moved, merge it in and start again from step 1. Afterwards, tell Arshaan which PR it was and what was merged.

**A check failed, or there is a valid P0 or P1:** don't merge. Explain each one in plain words and let Arshaan confirm which to fix. Fix those, start again from step 1, and merge the original PR with the fixes.

Report briefly: what passed, what failed, what you tried and saw, the valid P0 and P1 review findings (or that there were none), any smaller valid ones in a line each, and what was not checked. Attach the screenshots for UI changes. Sound, vibration, silent mode, Focus and a locked phone can't be verified in a simulator, so list any the change affects as "needs a real iPhone", with the steps to try.
