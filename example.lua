local lib = loadstring(game:HttpGet('https://raw.githubusercontent.com/02dcslol/brutality/main/libraries/ui.luau', true))()

local win = lib:new({
	title = 'Brutality',
	tag = '2.5',
	accent = Color3.fromRGB(186, 0, 0),
	key = Enum.KeyCode.RightShift,
	folder = 'brutality',
	blur = true
})

local combat = win:tab('Combat')
local visual = win:tab('Visual')

local aura = combat:mod({
	name = 'KillAura',
	key = Enum.KeyCode.R,
	callback = function(on)
		print('killaura', on)
	end
})
local mode = aura:drop({name = 'mode', list = {'Single', 'Switch', 'Multi'}, default = 'Single'})
aura.tag = function()
	return mode.val
end
aura:slider({name = 'range', min = 3, max = 6, step = 0.1, default = 3.5})
aura:slider({name = 'cps', min = 1, max = 20, step = 1, default = 12})
aura:toggle({name = 'swing', default = true})
aura:toggle({name = 'teamCheck', default = true})

local esp = visual:mod({name = 'PlayerESP'})
esp:toggle({name = 'box', default = true})
esp:toggle({name = 'tracer'})
esp:color({name = 'enemy', default = Color3.fromRGB(255, 60, 60)})
esp:box({name = 'filter', placeholder = 'player name'})

local theme = visual:mod({name = 'Theme'})
theme:color({
	name = 'accent',
	default = Color3.fromRGB(186, 0, 0),
	callback = function(c)
		win:accent(c)
	end
})

win.onchange = function()
	win:save('autosave')
end
win:load('autosave')
