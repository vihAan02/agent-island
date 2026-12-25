# Keeping the Mac awake: what is done

Agent Island aims to do everything [Amphetamine 6](https://github.com/x74353/Amphetamine) and PowerProtect 3 are documented to do, and to keep a Mac awake until a chosen agent finishes. This is the checklist. None of Amphetamine's code, its name, or its icon is used.

- **Tested**: built, and seen working on a real Mac.
- **Built**: built, with unit tests or a dry run, but not yet seen working for real.
- **Missing**: not built yet.

## Agents

| Feature | Status |
|---|---|
| Stay awake until a chosen session finishes | Tested |
| Stay awake until every agent finishes, those that start meanwhile included | Tested |
| Switch it on and off with a right-click on the menu bar icon | Tested |
| Count its background agents and commands | Built |
| Let go of a chat that has been silent for three hours, if nothing would say that it crashed | Built |
| When Claude needs you, sleep right away | Tested |
| When Claude needs you, wait a while first, or stay awake until answered | Built |
| Sleep through a usage limit, and wake for the reset | Tested with the lid closed and a made-up limit. A real one is still to come. The wake needs the lid helper installed |

## Lid helper

| Feature | Status |
|---|---|
| Stay awake with the lid closed, on battery or on power | Tested, for a few minutes at a time |
| Survive plugging in and unplugging | Tested |
| Sleep 20 seconds after the end if the lid is still closed | Tested on battery |
| Never sleep a plugged-in Mac that has an external display | Built |
| Go back to normal sleep if the app quits, crashes, or hangs | Tested. Right away after a crash, and after 13 seconds for an app that hangs |
| Put the Mac to sleep from the menu while the helper holds it awake | Built. Letting go first, and holding again after, are tested in a dry run |
| Wake at a set time | Tested with the lid closed, on battery |
| Install, update, and remove | Tested for installing. Updating and removing are built |

## a. Sessions

| Feature | Status |
|---|---|
| For a set time, or until turned off | Tested |
| Until a time of day | Built |
| While an app is open | Tested |
| While a program runs | Tested |
| While a file downloads | Tested |
| Add time to one | Built |
| Start one when the app opens | Tested |
| Time left in the menu bar | Built |
| End when the Mac is put to sleep, or on switching users | Built |

## b. Display

| Feature | Status |
|---|---|
| Keep the display on, or let it turn off | Tested |
| Start the screen saver on a display that is kept on | Built |
| Leave chosen apps alone while they are in front | Built |
| Turn the built-in display off when the lid closes | Built |

## c. Safety

| Feature | Status |
|---|---|
| Stop when the battery is low | Tested |
| Stop at a chosen heat level | Built |
| Stop in Low Power Mode | Built |

## d. Triggers from the Mac

| Feature | Status |
|---|---|
| A schedule | Tested |
| Power source | Tested |
| Battery level | Built. The reading is tested |
| Low Power Mode | Built. The reading is tested |
| Number of displays | Tested |
| Screen mirroring | Built |
| Idle time | Built. The reading is tested |
| CPU load | Built. The reading is tested |
| Sound playing | Built. The reading is tested |
| Camera or microphone in use | Built |
| A meeting is on | Built. Needs permission to see the calendars |
| A Focus with the app's filter | Built |

## e. Triggers from apps and scripts

| Feature | Status |
|---|---|
| An app is open | Tested |
| An app is in front | Built |
| A program runs | Tested |
| A folder changes | Tested |
| A signal that expires by itself | Tested through the hook helper. As a link, built |
| A script that prints on or off | Tested |

## f. Triggers from devices

| Feature | Status |
|---|---|
| A USB device is plugged in | Built. The reading is tested |
| A Bluetooth device is connected | Built. Needs permission to use Bluetooth |
| Sound comes out of a chosen output | Tested |
| A drive, disk image, or network drive is mounted | Tested with a disk image |

## g. Triggers from the network

| Feature | Status |
|---|---|
| On a Wi-Fi network | Built. Needs permission to know the location, which macOS puts the name under |
| An IP address, the start of one, or a range | Tested |
| A VPN is connected | Built. Reading that there is none is tested |
| A DNS server | Tested |
| Network traffic | Built. The reading is tested |
| A connection to or from a port | Tested, for the user's own programs. macOS shows an app no others |
| A remote session over SSH | Built |
| A remote session over Screen Sharing | Missing. No public way to see one was found |

## h. Rules that combine triggers

| Feature | Status |
|---|---|
| "All of" and "Any of" groups, one inside another | Tested |
| Display and screen saver chosen for each trigger | Tested for the display. The screen saver is built |
| A notification chosen for each trigger | Tested |
| Pause every trigger | Tested |
| A delay before one ended by hand can start again | Tested |

## i. Automation

[How to use it](automation.md)

| Feature | Status |
|---|---|
| AppleScript | Tested |
| `agentisland://` links | Tested through the hook helper. Opening one is built |
| Shortcuts, Spotlight, and Siri | Built. The bundle lists the actions |
| Signals that expire | Tested, in group e |
| Scripts that run at the start and end | Tested |
| Scripts that feed a trigger | Tested, in group e. Without settings of their own in the app |

## j. While you are away

| Feature | Status |
|---|---|
| Keep external and network drives from sleeping | Tested with a disk image |
| Lock the screen | Built. When it does so is tested, and locking itself is not |
| Move the mouse | Built. Needs permission under Accessibility |

## k. The app itself

| Feature | Status |
|---|---|
| Notifications at the start and end, saying why | Built. When one is due, and its words, are tested |
| Sounds at the start and end | Built |
| Keys that work in every app | Tested, up to macOS taking them and what each does. A real key press is not |
| Opening at login | Built |
| What else keeps this Mac awake | Tested |
| A history of what kept the Mac awake, and statistics | Tested |
| Choosing the menu bar icon, or an image of your own | Tested. The window for choosing a file is not |
