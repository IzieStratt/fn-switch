# FnSwitch

A macOS menu bar app that turns **Use F1, F2, etc. keys as standard function keys** on while
Minecraft (or any app you choose) is open, and off again when you close it.

## Install

```sh
brew install iziestratt/tap/fn-switch
brew services start fn-switch
```

The second line starts it now and at every login. It builds from source, so it needs macOS 13
or later and the Xcode command line tools.

## Menu bar icon

To run without it, pick **Hide Menu Bar Icon…** in its menu, or:

```sh
fnswitch --hide-icon   # fnswitch --show-icon brings it back
```

## Uninstall

```sh
brew services stop fn-switch
brew uninstall fn-switch
```

Stopping the service puts the toggle back to your normal setting.

## Upgrade

```sh
brew upgrade fn-switch
brew services restart fn-switch
```

## Develop

Stop FnSwitch first (`brew services stop fn-switch`). `./test.sh` then builds it and checks the
matching without touching your keyboard setting.
`./build.sh install` puts a local build in `~/Applications`.

## Rules

Rules live in `~/.config/fnswitch/config.json` (menu: **Edit Rules File**). Changes apply within
a couple of seconds.

```json
{
  "standardFunctionKeys": false,
  "rules": [
    { "name": "Minecraft", "minecraft": true, "when": "running" },
    { "name": "Blender shortcuts", "apps": ["Blender"], "when": "focused" },
    { "name": "Dev server", "command": ["node", "vite"] }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `standardFunctionKeys` (top level) | The toggle's state when no rule is active. |
| `showMenuBarIcon` (top level) | Set to `false` to hide the icon. |
| `name` | Your reason for the rule, shown in the menu. |
| `minecraft` | Matches the Java game itself, not the launcher. |
| `apps` | App names or bundle identifiers. |
| `command` | Matches a process whose command line contains all of these. |
| `when` | `running` (default) or `focused` (only while it is the front app). |
| `standardFunctionKeys` (in a rule) | State while the rule is active. Default `true`. |
| `enabled` | Set to `false` to keep a rule without using it. |

The first active rule in the list wins. The toggle is only changed when the wanted state
changes, and is put back to the top-level value when you quit. A new rules file takes your
current setting as that value. If the file has an error, fix it: unknown keys count as errors.
