# Agent Island

A native macOS app that shows every active **Claude Code** session and **Codex** thread as a small circle beside the MacBook notch. By default the circles line up to the left of the notch. When an agent starts working, a circle slides out of the notch like liquid pulling off the bezel. Once it is in place, its edges are rigid again, and so are the notch's: liquid only joins two shapes while one of them starts, stops, or is dragged up against the other. The circle shows Claude's mascot Clawd or the Codex pet at work, with a ring that lights up when the agent needs you. When the session ends, the circle slides back in.

| Status | Ring | Mascot |
|---|---|---|
| working | brand color (Claude coral, Codex blue) plus the effort light; purple at ultra effort | Clawd looks around; the pet types on its laptop |
| question: a permission prompt, AskUserQuestion, an MCP server's question, an approval, or request_user_input | amber, breathing slowly | Clawd raises its arms with a "?"; the pet waits |
| plan: plan mode, or a plan ready for review | violet | Clawd scans slowly; the pet reviews |
| error: StopFailure, a stream error, or a failed tool call | red. A failed tool call only flashes. | Clawd shakes; the pet plays its failed animation |
| complete | green sweep, then dims | Clawd jumps; the pet jumps, then idles |
| running a slash command: `/compact`, or any command you type | white, blinking | the circle turns into a white spinner |

- **Interrupting** an agent ends its turn quietly: the ring dims, and nothing turns green or red.
- **Work left in the background.** While a subagent or a workflow is still running after a turn, the circle keeps working. A shell left running, such as a dev server, only adds "1 task still running" to a finished card.

**Slash commands.** While Claude runs a command you typed, the whole circle becomes a white spinner: eight spokes lit one after another inside a blinking ring.
- `/compact` spins until compacting is done, then lands green. Claude compacting on its own when the context fills up spins too, then goes back to work.
- A command that expands into a prompt, such as `/review` or your own commands and skills, spins for its whole turn.
- A question, a ready plan, or an error still shows over the spinner, since those need you. The spinner comes back once you answer.
- The card says what the command is doing, for example "Compacting conversation…" or "/review · Bash(git diff main)".

**Effort** shows as light orbiting the ring while the agent works:
- **low to xhigh:** one to three comets, going faster and brighter at each tier.
- **max:** a shimmer all the way round.
- **ultracode** (Claude) and **ultra** (Codex): the ring turns purple, with a purple aurora sweeping round it, a breathing bloom, and sparks.

Hovering over a circle makes it swell slightly; nothing else happens until you click.
- **Click a circle** and it pours down into a card. The card shows the repo and branch, the chat title, and what the agent is doing right now: its last tool call, such as `Edit(IslandModel.swift)` or `Run(npm test)`.
- The card also shows a quick diff of the session's folder (`+128 −14 3 files`) and the agent's mode:
  - For Claude: Manual, Accept edits, Auto, Plan, Don't ask, or Bypass.
  - For Codex: Read only, Auto, Full access, or Plan.
- The diff counts uncommitted changes against the last commit, including new files. Git runs with the repository's hooks, fsmonitor, and diff drivers disabled, and never takes the index lock.
- **Click the card**, or **Open ↗**, to open that chat: the exact chat in the Claude app, or the thread in Codex.
- **Click another circle** and the open card turns into that agent's. On the same side of the notch it stays where it is; from one side to the other it slides across. A card that is dropped down stays down.
- **Click the circle again**, or anywhere else, to close the card without leaving what you are doing.

**The meters.** While a card is open, the notch reaches down beside it with three small rings: **5** for how much of the plan's 5 hours is used, **W** for the week, and **C** for how much of that agent's context. They follow the agent whose card is open, and the context moves with every answer it gives. A ring turns amber at 75% and red at 90%.
- **Click a ring** and it unrolls into a bar with the exact figure and more underneath, while the other two move aside. Click the bar to roll it up again, or another ring to open that one instead.
  - The two limits say when they reset, whether they last until then at this pace, and when they were last checked.
  - The context says how many tokens are taken and left, where Claude compacts, and the model.
- **Prefer bars?** Choose **Bars** under Usage Meters on the window's Island page. The notch then reaches down a little further with three bars, each with its name and percentage always in view, and clicking one unfolds the same details under it. The next card you open has them.
- Context is counted the way Claude's own `/context` does: against the window it compacts in, which is 400k on most big models unless you set another with `/autocompact`.
- **Where the figures come from.** Codex writes its limits and context to its rollout files after every answer. For Claude, the context comes from the transcript, and the limits from what Claude Code last saved in `~/.claude.json`. When those are over two minutes old and a Claude card is open, Agent Island runs `claude -p /usage`, which makes Claude Code fetch them again. That uses none of your plan, and Agent Island never touches your login.
- A dash means the figure is not known: nothing has been reported yet, or the limit has reset since.

**The drop-down.** The chevron at the bottom right of the card drops it down to show more. A card whose agent is waiting on you opens this way on its own, and its chevron carries an amber dot.
- **Answer Claude's questions.** When Claude asks with AskUserQuestion, the card shows the questions and their options. A single question is answered as soon as you click an option. With several questions, or several answers allowed, pick them and press **Send answers**. You can also type your own answer in the field.
- **Review a plan.** When Claude finishes a plan, the card shows it. **Approve** lets Claude go ahead in the mode it planned from. In a terminal session, **Approve, auto-accept edits** also switches to accept-edits; the Claude app ignores a mode set this way, so it isn't offered there. To ask for changes, type them in the field and press Return; Claude stays in plan mode.
  - Claude's own dialog stays up the whole time. Whichever you answer first wins, and the other one goes away.
- **See what it did.** A timeline shows what you asked, what the agent said, each tool it ran, and anything that failed, newest at the bottom. It works for Codex threads too.
- **Send the next message.** Type in the field and press Return.
  - **A chat in the Claude app:** Agent Island opens that chat, pastes the message into its own message box, and presses Return, so it goes as your own message, exactly as if you had typed it there. If Claude is busy, Claude queues it the way it does anything typed mid-turn. The Island page can make Return only paste, to send from Claude yourself.
    - Pasting takes Accessibility permission (Island page, or the prompt macOS shows the first time). Without it, the chat opens and the message waits on your clipboard for a ⌘V.
    - Keys are only pressed while Claude is in front with a text box focused in the lower half of its window. If Claude's box already has something typed in it, the message is pasted but not sent.
  - **A terminal session:** once the turn has ended, the message reaches Claude through a hook, marked as coming from Agent Island. While Claude is still working it waits for the turn to end; the × takes it back. Sessions that were already open when the hooks changed need a restart first, because Claude Code reads hooks when a session starts.
  - Codex threads show the timeline only; reply to them in the Codex app.

**Drag a circle** to move it to the other side of the notch, or to reorder it:
- The other circles slide aside to make room while you drag.
- A circle crossing the notch fuses with it like liquid.
- When you let go, the circle is thrown with the speed you gave it. It overshoots its place a little, swings back, and settles, the way the Dynamic Island moves.
- A side holds four circles. A circle dropped on a full side springs back to where it came from.

New circles land next to the notch on the left and push the others outward. When the left side is full, new circles go to the right. You can change the starting side in the window's Island page.

**On another display.** The island uses the display with a notch, or else the main one, until you drag it to another. When that display is unplugged it comes back to the Mac, and it returns with the display. A display you plug in has no notch, so there the island is a pill that floats just clear of the edge, about as thick as an iPhone's Dynamic Island. That is a little more than the menu bar. The circles come out of it the same way, and it opens up to show the meters. A Mac whose own display has no notch still gets one drawn.

**At a side of the screen.** Drag the island itself to the left or right edge, and it lives there from then on. It pulls out of the notch like a circle does, takes its circles along, and stands on end as it gets near a side. Drag it back to the top to have the notch again, or on to another display to keep it there. The window's Island page, under Position, and the menu bar menu have the same choice.

At a side it is a small pill, a little wider than one circle, with the agents' circles above and below it.
- It always shows the three meters as rings: **5** for the 5 hours, **W** for the week, and **C** for the context of the agent whose card you opened last, or else of the one that was busy last.
- **Click a ring** and the island opens into bars with their names and figures, and that meter says more. The circles move aside for it. Click the meter again, or anywhere else, to close it.
- **Click a circle** and its card opens beside it. The card and the island are never open at the same time.
- Since the rings are always there, the Claude plan's figures are looked up every ten minutes while Claude works, and every two while a card or the island is open. If none are known yet, it tries three times and then waits until Claude works.

## Keeping your Mac awake

Agent Island can keep your Mac awake **until a chosen session finishes**, and then let it sleep.

- **The quick way:** right-click the menu bar icon, or click it with two fingers. The Mac stays awake until every agent has finished, those that start meanwhile included. If none is working, the first has ten minutes to start. Right-click again to stop. The icon shows two filled circles while the Mac is kept awake, and one while it may sleep. The menu, the Awake page, and a key of your choice have the same switch, and the Awake page is where you change what it starts.
- **For one session,** turn it on with the cup button on a card, on the window's Agents page, or in the menu bar menu. Choose as many sessions as you like: the last one to finish lets the Mac sleep.
- **Finished** means the turn has been over for two minutes and nothing is left running in the background. A forgotten dev server stops counting after 30 minutes, and a subagent that has gone silent after an hour. The switch then turns itself off. Nothing says when Codex, or Claude run by a script, has crashed, so three hours of silence end those too.
- **When Claude needs you,** the Mac waits a while and then sleeps (30 minutes, adjustable), stays awake until you answer, or sleeps right away.
- **When you hit a usage limit,** the Mac may sleep. If Claude carries on by itself after a limit, the lid helper wakes the Mac three minutes before the reset.

It also does what a general keep-awake app does:
- **Timers:** for a while, until a time, or while an app is open, a program runs, or a file downloads.
- **Triggers** keep the Mac awake by themselves while something is so: a schedule, a meeting, the charger, a display, a drive, a Wi-Fi network, an app, a script of yours, and more. Combine them with "all of" and "any of".
- **While you are away:** keep the display on or let it turn off, start the screen saver, lock the screen, or keep a drive from sleeping.
- **Automation:** `agentisland://` links, AppleScript, Shortcuts, and your own scripts. [How to use them](docs/automation.md)
- **Notifications, sounds, keys that work in every app,** and a history of what kept the Mac awake and why it ended.

[The full list](docs/parity.md) says for each feature whether it is tested, built, or missing.

**It stops by itself** when the battery falls to 15%, or when macOS says the Mac is too hot. You can change both, and also stop in Low Power Mode.

**With the lid closed.** macOS lets only an administrator keep a closed Mac awake. For that, install the lid helper on the Awake page, or with `./scripts/power-helper.sh install`. It asks for your password. The helper can hold the Mac awake, wake it at a set time, and nothing else. If Agent Island quits or crashes, normal sleep comes back by itself. A closed Mac in a bag gets hot, so leave the heat limit on.

While the helper holds the Mac awake, macOS also ignores **Sleep** in the Apple menu. Use **Put This Mac to Sleep** in Agent Island's menu instead. The sessions you switched on carry on when you wake the Mac. A timer ends, unless you turn off **Stop when I put this Mac to sleep** on the Awake page.

> The lid helper has been tried on one MacBook, for a few minutes at a time: staying awake with the lid closed, going to sleep at the end, and waking for a made-up usage limit. A real usage limit, a whole night, and an external display are still to be tried.

**What it asks permission for.** Nothing until you use a feature that needs it:

| Permission | Needed for |
|---|---|
| Your password, once | The lid helper |
| Notifications | Saying when the Mac starts and stops being kept awake |
| Calendars | The meeting condition |
| Location | The name of the Wi-Fi network |
| Bluetooth | Whether a Bluetooth device is connected |
| Accessibility | Moving the mouse while you are away |

## Install

There is no prebuilt download yet. You build the app from the source on GitHub, which takes a minute or two.

**You need:**
- A Mac on macOS 26 or later. The circles sit beside the notch, so a MacBook with a notch is best.
- Xcode 26 or later, which brings Swift 6.2. Install it from the App Store and open it once to accept its license. The Command Line Tools alone (`xcode-select --install`) also work if they include Swift 6.2; check with `swift --version`.

**1. Get the code.** Either clone it with git:

```bash
git clone https://github.com/vihAan02/agent-island.git
```

Or, without git, open [github.com/vihAan02/agent-island](https://github.com/vihAan02/agent-island), click **Code → Download ZIP**, and double-click the ZIP to unpack it. The folder is called `agent-island-main`; use that name in the next step.

**2. Build the app.** In Terminal:

```bash
cd agent-island
./scripts/bundle.sh release
```

This builds `build/AgentIsland.app`. If Terminal says `permission denied`, run `chmod +x scripts/*.sh` and try again.

**3. Move it to Applications and open it:**

```bash
mv build/AgentIsland.app /Applications/
open /Applications/AgentIsland.app
```

Moving it is optional, but do it before you add hooks: the hooks point at wherever the app is when you add them.

**4. Set it up.** The first launch opens the window on the **Hooks** page. Press **Add Hooks** for Claude Code (and Codex, if you use it). Then start a Claude Code session, and its circle appears by the notch. See [Using it](#using-it) and [Hooks](#hooks) for the rest.

Because you built it yourself, macOS opens it without a Gatekeeper warning.

### Updating

```bash
cd agent-island
git pull
./scripts/bundle.sh release
rm -rf /Applications/AgentIsland.app && mv build/AgentIsland.app /Applications/
open /Applications/AgentIsland.app
```

If you downloaded the ZIP, download a fresh one instead of `git pull`. After updating, turn Agent Island off and on again under **System Settings → Privacy & Security → Accessibility** if you use sending from the card (see [Known limits](#known-limits)). Restart any open Claude Code sessions to pick up changed hooks.

### Uninstalling

1. Press **Remove Hooks** on the Hooks page (or run `/Applications/AgentIsland.app/Contents/MacOS/AgentIsland --uninstall-hooks`). This removes only Agent Island's entries from `~/.claude/settings.json`.
2. If you installed the lid helper, press **Remove** next to it on the Awake page (or run `./scripts/power-helper.sh uninstall`).
3. Quit Agent Island from its menu bar menu and delete `/Applications/AgentIsland.app`.
4. Optionally delete `~/Library/Application Support/AgentIsland` and `~/Library/Caches/AgentIsland`.

## Using it

Agent Island keeps to the menu bar. Its window stays hidden until you ask for it:
- **Open it** by launching the app from Finder, Spotlight, or Launchpad, even while it is already running. You can also use **Open Agent Island…** (⌘O) in the menu bar menu.
- **Close it** with ⌘W or the close button. The island keeps running beside the notch.
- **While the window is open**, the app has a Dock icon and shows in ⌘-Tab. Both go away again when you close it.
- A launch at login does not open the window.

The window has seven pages:
- **Agents** lists every live session: its mascot and status ring, repo and branch, what it is doing, and its effort level.
  - Double-click a row or press **Open** to jump to the chat.
  - **×** hides a circle until you next send that agent a message.
- **Awake**, **Triggers**, and **History** are about [keeping your Mac awake](#keeping-your-mac-awake).
- **Island** holds the settings:
  - **Watch Claude Code** and **Watch Codex** turn each agent on or off. The change is immediate: switching an agent off sends its circles back into the notch.
  - **New circles appear** on the left of the notch (the default) or the right.
  - **Circles** has two modes:
    - **Stay out while working** is the default.
    - **Pop, then tuck back:** a circle hides in the notch a few seconds after its news (adjustable). Questions, plans, and errors stay out until they're handled. Point at the notch to bring every circle back out.
  - **Usage Meters** show as **Rings** (the default) or **Bars** while a card is open.
  - **Codex Pet** picks the pet from a grid of previews.
- **Hooks** shows whether each agent's hooks are installed and whether they point at this copy of the app. It has buttons to add, repair, or remove them, and shows any error.
- **General** has the menu bar icon, notifications, sounds, and the keys that work in every app.

The first launch opens on **Hooks**, so you can decide there whether Agent Island may edit `~/.claude/settings.json`. The menu bar menu keeps quick versions of the toggles and the hook buttons.

## Hooks

The app finds sessions without hooks, but hooks make it precise. Without hooks, a permission prompt looks the same as a long-running tool.

- **Claude Code.** **Add Hooks** on the window's Hooks page, *Add Claude Hooks* in the menu, or `AgentIsland --install-hooks` adds entries to `~/.claude/settings.json`.
  - Almost every entry runs `agent-island-hook claude` with `async: true`, so it never blocks a turn and never prints anything that could affect a permission decision.
  - The events covered are SessionStart, UserPromptSubmit, UserPromptExpansion, PreToolUse (for AskUserQuestion and ExitPlanMode only), PostToolUse, PostToolUseFailure, PermissionRequest, PermissionDenied, Notification, Elicitation, ElicitationResult, Stop, StopFailure, SessionEnd, PreCompact, and PostCompact.
  - Two entries run `agent-island-hook claude --reply` and wait, so the card can answer:
    - **PermissionRequest for AskUserQuestion and ExitPlanMode.** Claude Code shows its own dialog at the same moment, and the first answer wins. The helper prints a decision only when you answer on the card.
    - **Stop**, with `asyncRewake`. It waits in the background after each turn, so it never holds a turn up. A message typed on the card makes it exit with status 2, which is what wakes the session.
  - A waiting hook gives up within 2 seconds unless the app says it will answer. The app lets go at once of a `Stop` from a session the Claude registry doesn't list, so a headless `claude -p` run never waits. A waiting hook lasts a day at most.
  - When a new version adds entries or changes how one runs, it updates hooks it installed before, at launch. Hooks you never added, or that run another copy of the app, are left alone.
  - The original file is backed up to `settings.json.agent-island.bak` before anything changes. Installing twice changes nothing.
  - To remove them, use **Remove Hooks** or `AgentIsland --uninstall-hooks`. This removes only Agent Island's entries.
- **Codex.** Opt in from the Hooks page or the menu, which writes `~/.codex/hooks/hooks.json`. Codex may ask you to trust the new hooks the first time. Codex works without hooks because its rollout files already report every status. Hooks can still catch approval requests that aren't written to rollouts.

> **The hook command is an absolute path into the app bundle.** If you move or rename `AgentIsland.app`, the Hooks page says the hooks point at another copy of the app. Press **Repair** to point them here. Until then every hook silently runs a binary that is no longer there.

The helper sends each hook's input to the app over a Unix socket at `~/Library/Application Support/AgentIsland/island.sock`. It gives up after 300ms if the app is closed, so a closed app never slows an agent down. Only the two waiting entries ever print anything or exit with a status other than 0.

## What gets detected

- **Claude Code**, both the Code tab in Claude.app and the terminal CLI:
  - Sessions come from the registry in `~/.claude/sessions/`, which gives each chat's title, folder, and busy/idle status.
  - The effort level and ultracode come from each session's launch arguments, and from its transcript as they change turn by turn.
  - How much each model holds comes from Claude Code's list of models in `~/.claude/cache/model-catalog/`, and from hooks, which say it outright.
  - Headless runs that never register show up once their hooks fire.
- **Codex**, both ChatGPT.app's Codex and the CLI: threads come from the rollout files in `~/.codex/sessions/`, and titles come from Codex's own thread database, opened read-only.
- **Not detected:** plain claude.ai or ChatGPT conversations. Nothing on disk reveals them.
- **Subagents** count toward the session that started them. They don't get a circle of their own.
- A circle appears on a session's first prompt, not just because the session is open.
- A finished session keeps its dimmed circle for 10 minutes, then leaves. A session that says nothing for an hour is dropped.

## Mascot art

None of the art is copied into this repository.
- **Clawd** is redrawn from the block characters the Claude Code CLI uses to draw it.
- **Codex pets** are read at runtime from the installed ChatGPT.app (its `webview.asar`, or `app.asar` in older versions), or from your own hatched pets in `~/.codex/pets/`. The frames the island uses are cached, shrunk to size, in `~/Library/Caches/AgentIsland`.
- Without ChatGPT.app, Codex circles fall back to a plain placeholder.

## Developing

```bash
swift build && swift test
APP=/tmp/AgentIsland.app ./scripts/bundle.sh debug   # a debug copy, away from the real one
./scripts/simulate.sh        # with the app running: walks a fake Claude session and
                             # Codex thread through every status
./scripts/simulate.sh ask    # leaves a question, then a plan, waiting for you to answer
                             # on the card, and prints what Claude would have received
```

`simulate.sh` pipes hook payloads through the real helper binary.

The app icon is an Icon Composer document, `Resources/AppIcon.icon`, with light, dark, and clear versions. After editing it, run `./scripts/icon.sh` (needs Xcode 27) to compile it into the `Assets.car` and `AppIcon.icns` that `bundle.sh` copies into the app.

The app's binary takes these flags. All but the last pair are in debug builds only:

| Flag | What it does |
|---|---|
| `--demo` | Fake sessions that cycle through every status and effort level |
| `--render <dir>` | Photographs the island in every state, and each page of the window, into PNG files, then exits. `--only usage,card` does just those sheets |
| `--probe [seconds]` | Prints the notch geometry and what the watchers find, whenever that changes, then exits (default 6 seconds). Opens the first Claude card, so it looks up the plan's limits too |
| `--install-hooks` / `--uninstall-hooks` | Adds or removes the Claude hooks, then exits |

With `--probe`, three more try out keeping the Mac awake: `--keep-awake` (until the first session it finds has finished), `--until <seconds, app:id, program:name, or file:path>`, and `--script <file>` (AppleScript commands, one on each line). `--sensors [seconds]` prints what the triggers can see.

Only one copy of the app runs at a time, so quit the menu bar copy before `--demo`. To run without touching your own setup, set `CFFIXED_USER_HOME` to an empty folder. You can override any preference for one run, for example `--probe 30 -visibility popThenTuck -tuckAfter 3`.

### How it fits together

```
hooks → agent-island-hook → socket ─┐
~/.claude and ~/.codex files ───────┴→ IslandModel → SessionReducer → IslandLayout → IslandView
```

- **`Ingest`** turns hook payloads, Claude's registry and transcripts, and Codex rollouts into `AgentEvent`s. It waits on file events rather than polling, with a slow check twice a minute in case one is missed.
- **`SessionReducer`** is the only place that decides what a session's status is. It is a plain value with no clock of its own, so every rule in it has a test.
- **`IslandModel`** owns the reducer, who sits where, and the pointer. Everything that moves is a `SpringMotion`, solved in closed form, so it can change course without a jump. The springs and the liquid are fitted to frame-by-frame recordings of a real Dynamic Island, and the tests hold them to it.
- **`Awake`** decides whether the Mac may sleep. `AwakePolicy` is a plain value too: what is switched on, the battery, the heat, and the time go in, and a verdict comes out. `PowerHold` then holds the Mac awake with ordinary macOS assertions.
- **`IslandView`** draws from one display link: 60 frames a second while something moves, 30 while a mascot works, and none at rest. The liquid and the card are SwiftUI, and each circle is a few Core Animation layers.
- **`NotchGeometry`** takes the notch's place and size from macOS. Its corners and flares follow the outline macOS uses for a MacBook Pro.
- **`agent-island-hook`** is the helper. It uses Darwin only, with no Foundation, so it starts fast.
- **`agent-island-power`** is the lid helper, and the only part that runs as root. It takes five commands (hold, release, wake at, cancel, and status), and only from the user who installed it.

## Known limits

- The circles sit in the menu bar strip and cover some menu items: up to 4 circles per side, next to the notch. On the left that means the frontmost app's own menus. Drag circles to the right, or set new ones to appear there, if they get in the way. Only the circles, and an open card and its meters, take clicks, so menu items between them still work.
- A circle's side lasts as long as its session. A new session starts on the preferred side again.
- The island is on one display at a time. Other displays have only been tried with made-up ones so far.
- CPU is about 0.1% or less when nothing is happening and roughly 1 to 3% while two agents work, in a release build on an M3 Pro.
- The Claude limits need a Claude Code recent enough to answer `/usage` with `-p`, signed in to a plan. Without that, they stay at whatever Claude Code last saved, or show a dash.
- Codex approval requests may not appear in rollout files. If a Codex circle never turns amber, add the Codex hooks.
- Clicking a terminal session brings its terminal app forward but can't pick the exact tab.
- Without an Apple Development certificate, the app is signed ad hoc, and macOS treats each rebuild as a new app: after `./scripts/bundle.sh`, turn Agent Island off and on again under Accessibility for pasting to keep working. With one in your keychain, `bundle.sh` uses it, and permissions last.
- Keeping a closed Mac awake relies on `pmset disablesleep`, which Apple does not document. A macOS update could break it.
- macOS shows an app only the user's own network connections, so a port condition does not see those of other users or the system.

## License

[MIT](LICENSE). Clawd and the Codex pets belong to Anthropic and OpenAI, and the license does not cover them. Agent Island is not connected to either, or to Amphetamine, and none of their code is in it.
