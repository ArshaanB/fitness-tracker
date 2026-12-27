# Fitness Tracker

- After any bug fix, feature or UI/UX change, run the `/verify` skill (`.claude/skills/verify/SKILL.md`) before calling the work done, and include its report. If you change the code again afterwards, run it again.

## iOS testing

Several sessions share Arshaan's Mac, and it slows to a crawl when each one keeps a simulator running.

- At most two simulators may be booted on the Mac at a time, across all sessions, and each session uses only one. Before booting, run `xcrun simctl list devices booted`. If two others are listed, wait for one to finish and do the work that needs no simulator meanwhile.
- Pass `-parallel-testing-enabled NO` to `xcodebuild test`, which can otherwise boot extra copies of the simulator.
- Shut your simulator down as soon as you stop using it, including while you fix code, run a review or wait for an answer. Delete it when the work is done, paused or abandoned.
- Only shut down or delete simulators you created. If another one looks left over, tell Arshaan its name and ask.

## Code review

run code review on all of them with high effort. Report back on findings which are p0 or p1 and check their validity. If they're valid, explain the issue simply.
