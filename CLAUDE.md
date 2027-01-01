# Fitness Tracker

## global rules (copy of ~/.claude/CLAUDE.md)

Copied 2027-01-01.

# git

- commit messages: single line, all lowercase
- before merging a PR, if the repo has a `/verify` skill, run it. If it passes with no open P0s or P1s, merge without waiting for me. Otherwise, stop and report. If the repo has no `/verify` skill, this rule doesn't apply

# testing

- we want to test new features/fixes we make every time, this can be using code if it's more back-end related, but if it's front-end related we need to test more visually, use libraries as needed/as you see fit

# coding

## iOS testing

Several sessions share this Mac, and it slows to a crawl when each one keeps a simulator running.

- At most two simulators may be booted at a time, across all sessions and projects, and each session uses only one. Before booting, run `xcrun simctl list devices booted`. If two others are listed, wait for one to finish and do the work that needs no simulator meanwhile.
- Pass `-parallel-testing-enabled NO` to `xcodebuild test`, which can otherwise boot extra copies of the simulator.
- Shut your simulator down as soon as you stop using it, including while you fix code, run a review or wait for an answer. Delete it when the work is done, paused or abandoned.
- Only shut down or delete simulators you created. If another one looks left over, tell me its name and ask.

## iOS deployments

- after a PR that changes the app is merged, upload a new TestFlight build without waiting for me
- if several PRs are about to merge, wait and upload one build with all of them
- first check the build on a copy of my latest backup. If any data is lost or changed, stop and report
