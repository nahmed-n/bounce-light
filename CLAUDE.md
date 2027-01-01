@AGENTS.md

# Before shipping

Run the `release-health` subagent (`.claude/agents/release-health.md`) on the final
commit before you ship a large deliverable. That means before you:

- open or merge a pull request that changes `src/` or `engine/`
- hand over or commit a rebuilt `BounceLight.rbxm` or phone test place
- publish a performance claim

Give it the base and head commits, and the Studio logs and screenshots you have.

- **DO NOT SHIP**: fix the cause and run it again. Don't open or merge the pull request.
- **HOLD**: run the Studio tests it asks for, then run it again with the results. If
  one can't be run, tell the user which and let them decide.
  If all that is missing is the "Rendering health" run on GitHub, open the pull
  request as a draft to start it, then check again once it finishes.
- **SHIP**: include its table in the pull request. Merging still needs the user's yes.

Any change after the check, however small, needs a new check. Small fixes to
documents don't need one.
