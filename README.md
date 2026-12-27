# Gitgem

A native macOS git client for working in many repos at once, with agents doing most of the work.

- **Needs You**: everything that waits for a person, across all repos, each with the button that settles it.
- **Activity**: what agents did, when, and whether they used a branch or worked on main.
- **Promote**: main → dev → production, for one repo or several together. What was committed right in a stage goes back with Merge Back, or with Merge with AI where git finds conflicts: your CLI suggests what belongs there. You see what it says and runs while it works, can write to it, and nothing is merged before you have seen it.
- Every repo has Changes, History, Branches and, if it has stages, Promote.
- **Ask**: an installed AI tool turns a sentence into git commands. They only run after you have seen them.

It uses the tools that are already on the Mac: `git`, `gh`, and `codex`, `claude` or `agy` (Antigravity), in this order: when one gives no answers, the next one gets the question. `cursor-agent` and `opencode` can be chosen too. It has no account and stores no keys.

## Build

Needs macOS 26 and Xcode 27.

```bash
Scripts/build.sh            # DerivedData/Gitgem.app
Scripts/build.sh install    # also copies it to /Applications and opens it
```

Or open `Gitgem.xcodeproj` and run it.

## Code

All code is in the Swift package `Packages/GitgemKit`; the app target only calls `GitgemMain.run()`. `Package.swift` lists the modules and which one may use which.

- `GitgemModel` says what the app knows (`AppModel`, `Repo`, `Need`) and can do (`Action`), and what it expects from the outside (`Services.swift`, `Engine.swift`).
- `GitKit`, `AgentKit`, `HubKit` and `SystemKit` are those services. `GitgemCore` ties them to the model.
- `GitgemUI` only shows the model and requests actions.

Rules the engine keeps:

- Reading never changes a repo, not even its index.
- Merging and promoting happen without checking anything out. If something fails halfway, everything goes back to where it was.
- Committing, discarding, merging, promoting, deleting and forced pushes are about what was on screen when you clicked. What came later is left alone, or it stops and says so.
- Discarded work stays in the repo under `refs/gitgem/discarded`. What a deletion or a forced push takes from others stays under `deleted` and `replaced`. Removed worktrees go to the Trash.
- AI tools can't change anything. Gitgem runs the commands itself, and only `git` and `gh`.
- Files that match "Never commit" aren't committed unless you say so explicitly. Neither are files over 100 MB in a repo on GitHub, because it would refuse the push. What Git LFS takes over is fine.

## Tests

```bash
Scripts/test.sh                          # all
Scripts/test.sh --filter GitKitTests     # some
Scripts/scenarios.sh                     # clicks through the whole app and compares what it did with what git says
Scripts/scenarios.sh commit promote      # some
```

They use throwaway repos and never show a window or touch the keyboard, the clipboard or the network.

`GitgemDemo` shows the app without real repos. It can also drive it from a script, in the background:

```bash
Scripts/demo.sh run --demo                                      # the app with demo data
Scripts/demo.sh shoot --out ~/Desktop --appearance light,dark   # a picture of every screen
echo "tree" | Scripts/demo.sh drive --demo --out ~/Desktop      # reads steps: press, menu, type, key, tree, shot …
```

| Variable | |
|---|---|
| `GITGEM_READ_ONLY=1` | Looks at real repos without fetching, changing or saving anything |
| `GITGEM_HOME=folder` | Keeps settings and cache there instead of `~/Library/Application Support/Gitgem` |
