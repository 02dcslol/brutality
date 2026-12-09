# brutality

roblox script hub. one loadstring, it picks the script for the game you're in.

```lua
loadstring(game:HttpGet('https://raw.githubusercontent.com/02dcslol/brutality/main/loader.lua', true))()
```

## games

| game | place id | script |
|---|---|---|
| bedwars 1.8 | 127823563508219 | `games/bedwars.luau` |

RightShift opens the menu. Insert hides the hud, End unloads.

## how it loads

- `loader.lua` looks up `game.PlaceId` in its list and downloads that game's script and assets.
- files are cached (`brutality/` for the hub, `isreal/` for bedwars). when `version.txt` here changes, the cached scripts are deleted and downloaded again.
- `shared.BrutalityDev = true` before the loadstring skips the update check and keeps your local files.
- unsupported game: you get a warning, nothing else runs.

## layout

```
loader.lua          entry point
version.txt         bump this to push an update
games/<name>.luau   one script per game
assets/<name>/      images a game script needs
libraries/ui.luau   the ui library
example.lua         ui library example
```

adding a game: drop `games/<name>.luau`, add its place id to the `games` table in `loader.lua`, bump `version.txt`.

# ui library

the brutality menu on its own. dark, accent-tinted, module cards with binds and folding settings.

```lua
local lib = loadstring(game:HttpGet('https://raw.githubusercontent.com/02dcslol/brutality/main/libraries/ui.luau', true))()
```

after the loader ran, `shared.brutality.ui()` returns it too (cached).

## window

```lua
local win = lib:new({
	title = 'Brutality',
	tag = '2.5',
	accent = Color3.fromRGB(186, 0, 0),
	key = Enum.KeyCode.RightShift,
	folder = 'brutality',
	blur = true,
	round = 0
})
```

| field | default | |
|---|---|---|
| title / tag | `library` / `''` | title, tag shows grey next to it |
| accent / hot | red / derived | the whole palette is built from the accent |
| key | RightShift | opens and closes the menu, escape also closes |
| folder | `uilib` | configs go to `<folder>/configs/*.json` |
| blur | false | blur behind the menu |
| round | 0 | corner radius, 0 = sharp like the original |
| open | true | start open |
| font | Arial | |

`win:open(state)` `win:accent(color)` `win:rename(title, tag)` `win:save(name)` `win:load(name)` `win:dump()` `win:apply(tbl)` `win:unload()`

`win.onopen = function(state) end` and `win.onchange = function() end` fire on menu toggle and on any value change.

`win.flags['KillAura']` is the module, `win.flags['KillAura.range']` is the option.

## tabs and modules

```lua
local combat = win:tab('Combat')
local aura = combat:mod({name = 'KillAura', key = Enum.KeyCode.R, callback = function(on) end})
```

left click a card to toggle it, right click to open its settings. click the bind box then press a key, backspace clears, escape cancels. binds only fire while the menu is closed.

`aura.on` `aura:set(state)` `aura:bindto(keycode)` `aura:expand(state)` `aura.tag = 'text'` or `function(mod) return 'text' end` (grey text on the card, refreshed 4x a second)

## options

```lua
aura:toggle({name = 'swing', default = true})
aura:slider({name = 'range', min = 3, max = 6, step = 0.1, default = 3.5, suffix = ''})
aura:drop({name = 'mode', list = {'Single', 'Switch'}, default = 'Single', fonts = false})
aura:color({name = 'color', default = Color3.new(1, 0, 0)})
aura:box({name = 'target', default = '', placeholder = 'player name'})
```

all take `callback = function(value) end` and `label = 'shown name'`. camelCase names show as `team check`.

each returns an option: `o.val` `o:get()` `o:set(v, silent)`, dropdowns also have `o:list(newList)`.

settings sort as dropdowns/boxes, switches, sliders, colors. a module with more than 6 gets foldable groups.

## notes

- callbacks run on their own thread, so a game function called from a callback can't break the menu.
- the gui goes into `gethui()`, then CoreGui, then PlayerGui, whichever works.
- configs save module state, binds and every option. colors are stored as hex.
- configs need `writefile`/`readfile`/`listfiles`; without them everything else still works.
