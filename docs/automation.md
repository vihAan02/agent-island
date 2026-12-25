# Automating Agent Island

Links, AppleScript, and Shortcuts all do the same few things: keep this Mac awake, let it sleep, pause triggers, and switch signals. None of them can do anything else.

## Links

| Link | What it does |
|---|---|
| `agentisland://start` | Keeps this Mac awake until you end it |
| `agentisland://start?minutes=60` | For a while, up to a week |
| `agentisland://start?session=<id>` | Until that agent session finishes |
| `agentisland://extend?minutes=30` | Gives a timer longer |
| `agentisland://end` | Ends everything that is keeping it awake |
| `agentisland://triggers?state=off` | Pauses every trigger. `on` lets them carry on |
| `agentisland://signal?name=build&state=on` | Switches a signal a trigger goes by |

Open one from anywhere:

```bash
open -g 'agentisland://start?minutes=60'
```

Or send it through the hook helper, which never opens the app:

```bash
echo '{"url":"agentisland://signal?name=build&state=on"}' | /Applications/AgentIsland.app/Contents/MacOS/agent-island-hook link
```

## AppleScript

```applescript
tell application "Agent Island"
    keep awake for 60
    keep awake until session "the id"
    extend awake by 30
    if awake is on then awake summary
    awake time left -- in seconds. 0 with no timer, -1 with one that has no end
    switch signal "build" to true
    pause triggers
    resume triggers
    let sleep
end tell
```

## Shortcuts, Spotlight, and Siri

Search for Agent Island in Shortcuts. The actions are Keep This Mac Awake, Let This Mac Sleep, Is This Mac Being Kept Awake?, Pause Agent Island Triggers, and Switch an Agent Island Signal.

## Your own scripts

- **At the start and end:** choose them on the Awake page. `AGENT_ISLAND_AWAKE` is `on` or `off`, and `AGENT_ISLAND_WHY` says why.
- **To feed a trigger:** add a Script condition to it. The script prints `on` or `off` on its first line. One that fails, or takes over 20 seconds, counts as neither.
