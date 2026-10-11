---
name: openspec-fanout
description: Clear easy OpenSpec backlog items via delegated per-task subagents
---
1. List open OpenSpec changes and classify each as easy (no browser/manual dependency) or blocked.
2. For each easy change, spawn one subagent per task group. Use Sonnet for mechanical edits and verification; Opus only for spec/design work.
3. Each delegate must run the full build and test suite before reporting back.
4. Collect results, commit each change separately to dev, and archive completed changes.
5. Report a table of: change, status, tests passing, blocked-on.
