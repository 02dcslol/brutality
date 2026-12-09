local cloneref = cloneref or function(obj)
	return obj
end
local plrs = cloneref(game:GetService('Players'))
local uis = cloneref(game:GetService('UserInputService'))
local run = cloneref(game:GetService('RunService'))
local http = cloneref(game:GetService('HttpService'))
local tween = cloneref(game:GetService('TweenService'))

local isfile = isfile or function(file)
	local suc, res = pcall(function()
		return readfile(file)
	end)
	return suc and res ~= nil and res ~= ''
end
local delfile = delfile or function(file)
	writefile(file, '')
end

local floor, min, max, clamp = math.floor, math.min, math.max, math.clamp
local white, grey = Color3.fromRGB(215, 215, 215), Color3.fromRGB(143, 143, 143)
local groups = {nil, 'switches', 'sliders', 'colors'}
local order = {drop = 1, box = 1, toggle = 2, slider = 3, color = 4}
local props = {
	GuiObject = {'BackgroundColor3'},
	TextLabel = {'TextColor3'},
	TextButton = {'TextColor3'},
	TextBox = {'TextColor3', 'PlaceholderColor3'},
	UIStroke = {'Color'},
	ScrollingFrame = {'ScrollBarImageColor3'},
	ImageLabel = {'ImageColor3'},
	ImageButton = {'ImageColor3'}
}
local rainbow = {}
for i = 0, 6 do
	table.insert(rainbow, ColorSequenceKeypoint.new(i / 6, Color3.fromHSV(i / 6, 1, 1)))
end
rainbow = ColorSequence.new(rainbow)

local lib = {ver = '1.0.0'}
local win = {}
win.__index = win
local tab = {}
tab.__index = tab
local mod = {}
mod.__index = mod
local opt = {}
opt.__index = opt

local function mk(class, data, parent)
	local obj = Instance.new(class)
	for i, v in data do
		obj[i] = v
	end
	obj.Parent = parent
	return obj
end

local function rnd(obj, r)
	if r and r > 0 then
		mk('UICorner', {CornerRadius = UDim.new(0, r)}, obj)
	end
end

local function stk(obj, col)
	return mk('UIStroke', {Color = col, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border}, obj)
end

local function pal(acc, hot)
	local h, s, v = acc:ToHSV()
	local k = min(1, s * 1.25)
	return {
		acc = acc,
		hot = hot or Color3.fromHSV(h, s * 0.87, min(1, v * 1.24)),
		bg = Color3.fromHSV(h, 0.17 * k, 0.047),
		panel = Color3.fromHSV(h, 0.28 * k, 0.071),
		card = Color3.fromHSV(h, 0.3 * k, 0.09),
		hover = Color3.fromHSV(h, 0.47 * k, 0.133),
		line = Color3.fromHSV(h, 0.89 * k, 0.275),
		off = Color3.fromHSV(h, 0.33 * k, 0.165)
	}
end

local function pretty(str)
	return (str:gsub('(%l)(%u)', '%1 %2')):lower()
end

local function fmt(v, step)
	if step >= 1 then
		return tostring(floor(v + 0.5))
	elseif step >= 0.1 then
		return ('%.1f'):format(v)
	end
	return ('%.2f'):format(v)
end

local function snap(v, lo, hi, step)
	v = clamp(floor(v / step + 0.5) * step, lo, hi)
	return step >= 1 and floor(v + 0.5) or v
end

local function call(func, ...)
	if type(func) ~= 'function' then return end
	local args = table.pack(...)
	task.spawn(function()
		local suc, res = pcall(func, table.unpack(args, 1, args.n))
		if not suc then
			warn('[ui] '..tostring(res))
		end
	end)
end

local function hui()
	local suc, res = pcall(function()
		return gethui and gethui()
	end)
	if suc and typeof(res) == 'Instance' then
		return res
	end
	local core = cloneref(game:GetService('CoreGui'))
	local probe = Instance.new('Folder')
	suc = pcall(function()
		probe.Parent = core
	end)
	probe:Destroy()
	return suc and core or plrs.LocalPlayer:WaitForChild('PlayerGui')
end

local function font(name)
	local suc, res = pcall(function()
		return Enum.Font[name]
	end)
	return suc and res or nil
end

function lib:new(cfg)
	cfg = cfg or {}
	local self = setmetatable({
		title = cfg.title or 'library',
		tag = cfg.tag or '',
		font = cfg.font or Enum.Font.Arial,
		r = cfg.round or 0,
		key = cfg.key or Enum.KeyCode.RightShift,
		blurOn = cfg.blur == true,
		dir = cfg.folder or 'uilib',
		col = pal(cfg.accent or Color3.fromRGB(186, 0, 0), cfg.hot),
		tabs = {},
		mods = {},
		flags = {},
		conns = {},
		shown = false,
		alive = true
	}, win)
	self.painted = table.clone(self.col)
	self:make()
	self:keys()
	if cfg.open ~= false then
		self:open(true)
	end
	return self
end

function win:on(sig, func)
	local c = sig:Connect(func)
	table.insert(self.conns, c)
	return c
end

function win:make()
	local col, r = self.col, self.r
	self.gui = mk('ScreenGui', {
		Name = http:GenerateGUID(false):sub(1, 8),
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 1000,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Enabled = false
	}, hui())
	self.scale = mk('UIScale', {Scale = 1}, self.gui)
	local main = mk('Frame', {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(640, 420),
		BackgroundColor3 = col.bg,
		BackgroundTransparency = 0.08,
		BorderSizePixel = 0
	}, self.gui)
	rnd(main, r > 0 and r + 2 or 0)
	mk('UIStroke', {Color = col.line, Thickness = 1}, main)
	self.main = main
	self.strip = mk('Frame', {Size = UDim2.new(0, 2, 1, 0), BackgroundColor3 = col.acc, BorderSizePixel = 0, ZIndex = 3}, main)
	local top = mk('Frame', {Size = UDim2.new(1, 0, 0, 44), BackgroundTransparency = 1}, main)
	self.head = mk('TextLabel', {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(18, 0),
		Size = UDim2.new(0, 260, 1, 0),
		Font = Enum.Font.ArialBold,
		TextSize = 17,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = white,
		RichText = true,
		Text = ''
	}, top)
	self.side = mk('Frame', {
		Position = UDim2.fromOffset(10, 48),
		Size = UDim2.new(0, 130, 1, -58),
		BackgroundColor3 = col.panel,
		BorderSizePixel = 0
	}, main)
	rnd(self.side, r)
	mk('UIListLayout', {Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder}, self.side)
	mk('UIPadding', {PaddingTop = UDim.new(0, 8), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8)}, self.side)
	self.list = mk('ScrollingFrame', {
		Position = UDim2.fromOffset(150, 48),
		Size = UDim2.new(1, -160, 1, -58),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = col.line,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y
	}, main)
	mk('UIListLayout', {Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder}, self.list)
	mk('UIPadding', {PaddingRight = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8)}, self.list)
	self.find = mk('TextBox', {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -14, 0.5, 0),
		Size = UDim2.fromOffset(190, 24),
		BackgroundColor3 = col.panel,
		BorderSizePixel = 0,
		ClearTextOnFocus = false,
		Font = self.font,
		TextSize = 14,
		TextColor3 = white,
		PlaceholderText = 'search',
		PlaceholderColor3 = grey,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = ''
	}, top)
	rnd(self.find, r)
	mk('UIPadding', {PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8)}, self.find)
	stk(self.find, col.line)
	self:on(self.find:GetPropertyChangedSignal('Text'), function()
		self:search()
	end)

	local drag, pos, from
	self:on(top.InputBegan, function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			drag, pos, from = true, main.Position, input.Position
		end
	end)
	self:on(uis.InputChanged, function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseMovement then return end
		if drag then
			local d = (input.Position - from) / self.scale.Scale
			main.Position = UDim2.new(pos.X.Scale, pos.X.Offset + d.X, pos.Y.Scale, pos.Y.Offset + d.Y)
		elseif self.slide then
			self.slide(input.Position.X)
		end
	end)
	self:on(uis.InputEnded, function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			drag = false
			self.slide = nil
		end
	end)
	self:cfgs()
end

function win:paint()
	self.head.Text = ('<font color="#%s">%s</font> <font color="#8f8f8f">%s</font>'):format(self.col.acc:ToHex(), self.title, self.tag)
end

function win:rename(title, tag)
	self.title = title or self.title
	self.tag = tag or self.tag
	self:paint()
end

function win:open(state)
	if state == nil then
		state = not self.shown
	end
	self.shown = state
	self.bind = nil
	self.slide = nil
	self.gui.Enabled = state
	self:blur(state)
	if state then
		local cam = workspace.CurrentCamera
		self.scale.Scale = clamp((cam and cam.ViewportSize.Y or 1080) / 1080, 0.8, 1.4)
		self:paint()
		self:redraw()
	end
	call(self.onopen, state)
end

function win:blur(state)
	local want = state and self.blurOn
	local b = self.fx
	if want and not (b and b.Parent) then
		b = mk('BlurEffect', {Size = 0}, workspace.CurrentCamera)
		self.fx = b
	end
	if not (b and b.Parent) then return end
	local tw = tween:Create(b, TweenInfo.new(0.2), {Size = want and 14 or 0})
	tw:Play()
	if not want then
		tw.Completed:Connect(function()
			if self.fx == b and not self.shown then
				b:Destroy()
				self.fx = nil
			end
		end)
	end
end

function win:accent(acc, hot)
	local new = pal(acc, hot)
	local map, any = {}, false
	for i, c in new do
		local old = self.painted[i]
		if old and old:ToHex() ~= c:ToHex() then
			map[old:ToHex()] = c
			any = true
		end
		self.col[i] = c
	end
	self.painted = table.clone(new)
	self:paint()
	if not any then return end
	for _, obj in self.gui:GetDescendants() do
		for class, list in props do
			if obj:IsA(class) then
				for _, p in list do
					local c = map[obj[p]:ToHex()]
					if c then
						obj[p] = c
					end
				end
			end
		end
	end
	self:redraw()
end

function win:keys()
	self:on(uis.InputBegan, function(input, busy)
		if not self.alive or input.UserInputType ~= Enum.UserInputType.Keyboard then return end
		if uis:GetFocusedTextBox() then return end
		local key = input.KeyCode
		if self.bind then
			return self:setbind(self.bind, key)
		end
		if key == self.key then
			return self:open()
		end
		if self.shown then
			if key == Enum.KeyCode.Escape then
				self:open(false)
			end
			return
		end
		if busy then return end
		for _, m in self.mods do
			if m.key == key then
				m:set(not m.on)
			end
		end
	end)
	local t = 0
	self:on(run.Heartbeat, function(dt)
		if not self.shown then return end
		t += dt
		if t >= 0.25 then
			t = 0
			self:redraw()
		end
	end)
end

function win:setbind(m, key)
	if key == Enum.KeyCode.Backspace or key == Enum.KeyCode.Delete then
		m.key = nil
	elseif key ~= Enum.KeyCode.Escape and key ~= self.key then
		for _, v in self.mods do
			if v ~= m and v.key == key then
				v.key = nil
			end
		end
		m.key = key
	end
	self.bind = nil
	self:redraw()
	self:dirty()
end

function win:dirty()
	call(self.onchange)
end

function win:tab(name)
	if self.tabs[name] then
		return self.tabs[name]
	end
	local t = setmetatable({win = self, name = name}, tab)
	t.btn = mk('TextButton', {
		Size = UDim2.new(1, 0, 0, 32),
		BackgroundColor3 = self.col.panel,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = self.font,
		TextSize = 14,
		TextColor3 = grey,
		Text = name,
		LayoutOrder = #self.side:GetChildren()
	}, self.side)
	rnd(t.btn, self.r)
	t.btn.MouseButton1Click:Connect(function()
		self:show(name)
	end)
	self.tabs[name] = t
	if not self.cur then
		self:show(name)
	end
	return t
end

function win:show(name)
	local col = self.col
	self.cur = name
	if self.find.Text ~= '' then
		self.find.Text = ''
	end
	self.list.Visible = true
	self.cfg.Visible = false
	self.cfgbtn.BackgroundColor3 = col.panel
	self.cfgbtn.TextColor3 = grey
	for i, t in self.tabs do
		t.btn.BackgroundColor3 = i == name and col.card or col.panel
		t.btn.TextColor3 = i == name and white or grey
	end
	for _, m in self.mods do
		m.ui.frame.Visible = m.tab.name == name
	end
	self.list.CanvasPosition = Vector2.zero
	self:redraw()
end

function win:search()
	local q = self.find.Text:lower():gsub('%s', '')
	if q == '' then
		if self.cur then
			self:show(self.cur)
		end
		return
	end
	self.list.Visible = true
	self.cfg.Visible = false
	for _, t in self.tabs do
		t.btn.BackgroundColor3 = self.col.panel
		t.btn.TextColor3 = grey
	end
	for _, m in self.mods do
		m.ui.frame.Visible = m.name:lower():find(q, 1, true) ~= nil
	end
	self.list.CanvasPosition = Vector2.zero
	self:redraw()
end

function win:redraw()
	for _, m in self.mods do
		if m.ui.frame.Visible then
			m:draw()
		end
	end
end

function win:switch(parent)
	local col = self.col
	local track = mk('Frame', {Size = UDim2.fromOffset(34, 18), BackgroundColor3 = col.off, BorderSizePixel = 0}, parent)
	rnd(track, self.r > 0 and 9 or 0)
	local knob = mk('Frame', {Size = UDim2.fromOffset(14, 14), Position = UDim2.fromOffset(2, 2), BackgroundColor3 = white, BorderSizePixel = 0}, track)
	rnd(knob, self.r > 0 and 7 or 0)
	return track, function(state)
		track.BackgroundColor3 = state and self.col.acc or self.col.off
		knob.Position = UDim2.fromOffset(state and 18 or 2, 2)
	end
end

function tab:mod(cfg)
	cfg = type(cfg) == 'string' and {name = cfg} or cfg or {}
	local w = self.win
	local col = w.col
	local m = setmetatable({
		win = w,
		tab = self,
		name = cfg.name or 'module',
		on = false,
		key = cfg.key,
		tag = cfg.tag,
		func = cfg.callback,
		opts = {},
		built = false,
		open = false
	}, mod)
	local frame = mk('Frame', {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = col.card,
		BorderSizePixel = 0,
		LayoutOrder = #w.mods + 1,
		Visible = w.cur == self.name and w.find.Text == ''
	}, w.list)
	rnd(frame, w.r)
	mk('UIListLayout', {SortOrder = Enum.SortOrder.LayoutOrder}, frame)
	local head = mk('TextButton', {Size = UDim2.new(1, 0, 0, 42), BackgroundTransparency = 1, Text = '', LayoutOrder = 0, AutoButtonColor = false}, frame)
	local arrow = mk('TextLabel', {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(10, 0),
		Size = UDim2.new(0, 14, 1, 0),
		Font = Enum.Font.ArialBold,
		TextSize = 12,
		TextColor3 = grey,
		Text = '>'
	}, head)
	local strip = mk('Frame', {Size = UDim2.new(0, 2, 1, 0), BackgroundColor3 = col.acc, BorderSizePixel = 0, Visible = false}, head)
	local label = mk('TextLabel', {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(30, 0),
		Size = UDim2.new(0, 140, 1, 0),
		Font = w.font,
		TextSize = 15,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = white,
		Text = m.name
	}, head)
	local info = mk('TextLabel', {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(170, 0),
		Size = UDim2.new(1, -330, 1, 0),
		Font = w.font,
		TextSize = 12,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		TextColor3 = grey,
		Text = ''
	}, head)
	local bind = mk('TextButton', {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -62, 0.5, 0),
		Size = UDim2.fromOffset(84, 24),
		BackgroundColor3 = col.panel,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = w.font,
		TextSize = 12,
		TextColor3 = grey,
		Text = ''
	}, head)
	rnd(bind, w.r)
	local track, flip = w:switch(head)
	track.AnchorPoint = Vector2.new(1, 0.5)
	track.Position = UDim2.new(1, -14, 0.5, 0)
	local body = mk('Frame', {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = 1,
		Visible = false
	}, frame)
	mk('UIListLayout', {SortOrder = Enum.SortOrder.LayoutOrder}, body)
	mk('UIPadding', {PaddingBottom = UDim.new(0, 6)}, body)
	m.ui = {frame = frame, arrow = arrow, strip = strip, label = label, info = info, bind = bind, body = body, flip = flip}
	head.MouseButton1Click:Connect(function()
		m:set(not m.on)
	end)
	head.MouseButton2Click:Connect(function()
		m:expand(not m.open)
	end)
	head.MouseEnter:Connect(function()
		frame.BackgroundColor3 = w.col.hover
	end)
	head.MouseLeave:Connect(function()
		frame.BackgroundColor3 = w.col.card
	end)
	bind.MouseButton1Click:Connect(function()
		local old = w.bind
		w.bind = m
		if old and old ~= m then
			old:draw()
		end
		m:draw()
	end)
	table.insert(w.mods, m)
	w.flags[m.name] = m
	if cfg.enabled then
		m:set(true)
	end
	m:draw()
	return m
end

function mod:draw()
	local w, ui = self.win, self.ui
	ui.flip(self.on)
	ui.strip.Visible = self.on
	ui.strip.BackgroundColor3 = w.col.acc
	ui.label.TextColor3 = self.on and w.col.hot or white
	if w.bind == self then
		ui.bind.Text = '...'
		ui.bind.TextColor3 = w.col.acc
	else
		ui.bind.Text = self.key and self.key.Name or 'none'
		ui.bind.TextColor3 = grey
	end
	local t = self.tag
	if type(t) == 'function' then
		local suc, res = pcall(t, self)
		t = suc and res or ''
	end
	ui.info.Text = tostring(t or '')
end

function mod:set(state, silent)
	state = state and true or false
	if self.on == state then return end
	self.on = state
	self:draw()
	if not silent then
		call(self.func, state)
		self.win:dirty()
	end
end

function mod:bindto(key)
	self.key = key
	self:draw()
end

function mod:expand(state)
	if state and not self.built then
		self:build()
	end
	self.open = state
	self.ui.body.Visible = state
	self.ui.arrow.Text = state and 'v' or '>'
end

function mod:add(kind, cfg, val)
	local o = setmetatable({mod = self, kind = kind, name = cfg.name or kind, val = val, def = val, func = cfg.callback, cfg = cfg}, opt)
	table.insert(self.opts, o)
	self.win.flags[self.name..'.'..o.name] = o
	if self.built then
		self:rebuild()
	end
	return o
end

function mod:toggle(cfg)
	return self:add('toggle', cfg, cfg.default == true)
end

function mod:slider(cfg)
	local lo, hi, step = cfg.min or 0, cfg.max or 100, cfg.step or 1
	if step <= 0 then step = 1 end
	if hi < lo then lo, hi = hi, lo end
	cfg.min, cfg.max, cfg.step = lo, hi, step
	return self:add('slider', cfg, snap(cfg.default or lo, lo, hi, step))
end

function mod:drop(cfg)
	cfg.list = cfg.list or {}
	local def = cfg.default
	if def == nil or not table.find(cfg.list, def) then
		def = cfg.list[1] or ''
	end
	return self:add('drop', cfg, def)
end

function mod:color(cfg)
	return self:add('color', cfg, typeof(cfg.default) == 'Color3' and cfg.default or Color3.new(1, 1, 1))
end

function mod:box(cfg)
	return self:add('box', cfg, tostring(cfg.default or ''))
end

function mod:rebuild()
	for _, v in self.ui.body:GetChildren() do
		if v:IsA('GuiObject') then
			v:Destroy()
		end
	end
	for _, o in self.opts do
		o.draw = nil
	end
	self.built = false
	if self.open then
		self:build()
	end
end

function opt:set(v, silent)
	local cfg = self.cfg
	if self.kind == 'toggle' then
		v = v and true or false
	elseif self.kind == 'slider' then
		v = tonumber(v)
		if not v then return end
		v = snap(v, cfg.min, cfg.max, cfg.step)
	elseif self.kind == 'drop' then
		if not table.find(cfg.list, v) then return end
	elseif self.kind == 'color' then
		if typeof(v) ~= 'Color3' then return end
	else
		v = tostring(v)
	end
	local same = self.kind == 'color' and self.val:ToHex() == v:ToHex() or self.val == v
	self.val = v
	if self.draw then
		self.draw()
	end
	if not same and not silent then
		call(self.func, v)
		self.mod.win:dirty()
	end
end

function opt:get()
	return self.val
end

function opt:list(list)
	if self.kind ~= 'drop' then return end
	self.cfg.list = list
	if not table.find(list, self.val) then
		self.val = list[1] or ''
	end
	self.mod:rebuild()
end

function mod:build()
	local w = self.win
	local body = self.ui.body
	local rows = {}
	for i, o in self.opts do
		table.insert(rows, {o = o, g = order[o.kind], i = i})
	end
	table.sort(rows, function(a, b)
		if a.g ~= b.g then
			return a.g < b.g
		end
		return a.i < b.i
	end)
	local count = {0, 0, 0, 0}
	for _, v in rows do
		count[v.g] += 1
	end
	local fold = #rows > 6
	local secs, last, n = {}, nil, 0
	for _, v in rows do
		local o, g = v.o, v.g
		if fold and g ~= last and g > 1 then
			last = g
			n += 2
			local sec = {rows = {}, open = count[g] <= 3}
			secs[g] = sec
			local head = mk('TextButton', {
				Size = UDim2.new(1, 0, 0, 24),
				BackgroundTransparency = 1,
				AutoButtonColor = false,
				Font = w.font,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = grey,
				Text = '',
				LayoutOrder = n
			}, body)
			mk('UIPadding', {PaddingLeft = UDim.new(0, 14)}, head)
			local function txt()
				head.Text = (sec.open and 'v  ' or '>  ')..groups[g]..' ('..count[g]..')'
			end
			txt()
			head.MouseButton1Click:Connect(function()
				sec.open = not sec.open
				txt()
				for _, r in sec.rows do
					r.Visible = sec.open
				end
			end)
		end
		n += 2
		local row = mk('Frame', {Size = UDim2.new(1, 0, 0, 28), BackgroundTransparency = 1, LayoutOrder = n}, body)
		local sec = fold and secs[g]
		if sec then
			table.insert(sec.rows, row)
			row.Visible = sec.open
		end
		mk('TextLabel', {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(14, 0),
			Size = UDim2.new(0.45, 0, 1, 0),
			Font = w.font,
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = grey,
			Text = o.cfg.label or pretty(o.name)
		}, row)
		self['row'..o.kind](self, o, row, n + 1)
	end
	self.built = true
end

function mod:rowtoggle(o, row)
	local track, flip = self.win:switch(row)
	track.AnchorPoint = Vector2.new(1, 0.5)
	track.Position = UDim2.new(1, -14, 0.5, 0)
	o.draw = function()
		flip(o.val)
	end
	o.draw()
	mk('TextButton', {BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Text = ''}, row).MouseButton1Click:Connect(function()
		o:set(not o.val)
	end)
end

function mod:rowslider(o, row)
	local w = self.win
	local cfg = o.cfg
	local bar = mk('Frame', {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -64, 0.5, 0),
		Size = UDim2.new(0.4, 0, 0, 6),
		BackgroundColor3 = w.col.off,
		BorderSizePixel = 0
	}, row)
	rnd(bar, w.r > 0 and 3 or 0)
	local fill = mk('Frame', {Size = UDim2.fromScale(0, 1), BackgroundColor3 = w.col.acc, BorderSizePixel = 0}, bar)
	rnd(fill, w.r > 0 and 3 or 0)
	local num = mk('TextBox', {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -14, 0, 0),
		Size = UDim2.new(0, 44, 1, 0),
		Font = w.font,
		TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = white,
		ClearTextOnFocus = false
	}, row)
	o.draw = function()
		local a = cfg.max > cfg.min and (o.val - cfg.min) / (cfg.max - cfg.min) or 0
		fill.Size = UDim2.fromScale(clamp(a, 0, 1), 1)
		num.Text = fmt(o.val, cfg.step)..(cfg.suffix or '')
	end
	o.draw()
	num.FocusLost:Connect(function()
		local v = tonumber((num.Text:gsub(',', '.'):gsub('[^%d%.%-]', '')))
		if v then
			o:set(v)
		end
		o.draw()
	end)
	local function apply(x)
		local a = clamp((x - bar.AbsolutePosition.X) / max(bar.AbsoluteSize.X, 1), 0, 1)
		o:set(cfg.min + (cfg.max - cfg.min) * a)
	end
	local hit = mk('TextButton', {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -60, 0.5, 0),
		Size = UDim2.new(0.4, 8, 1, 0),
		Text = ''
	}, row)
	hit.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			w.slide = apply
			apply(input.Position.X)
		end
	end)
end

function mod:rowdrop(o, row, n)
	local w = self.win
	local col = w.col
	local list = o.cfg.list
	local fonts = o.cfg.fonts == true
	local btn = mk('TextButton', {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -14, 0.5, 0),
		Size = UDim2.new(0.5, 0, 0, 22),
		BackgroundColor3 = col.bg,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = w.font,
		TextSize = 14,
		TextColor3 = white,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = ''
	}, row)
	rnd(btn, w.r)
	mk('UIPadding', {PaddingLeft = UDim.new(0, 6)}, btn)
	stk(btn, col.line)
	local arrow = mk('TextLabel', {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -6, 0, 0),
		Size = UDim2.new(0, 12, 1, 0),
		Font = Enum.Font.ArialBold,
		TextSize = 12,
		TextColor3 = grey,
		Text = 'v'
	}, btn)
	local hold = mk('Frame', {
		Size = UDim2.new(1, 0, 0, min(#list, 8) * 24 + 6),
		BackgroundTransparency = 1,
		LayoutOrder = n,
		Visible = false
	}, self.ui.body)
	local box = mk('ScrollingFrame', {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -14, 0, 0),
		Size = UDim2.new(0.5, 0, 1, -6),
		BackgroundColor3 = col.bg,
		BorderSizePixel = 0,
		ScrollBarThickness = 3,
		ScrollBarImageColor3 = col.acc,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y
	}, hold)
	rnd(box, w.r)
	stk(box, col.line)
	mk('UIListLayout', {SortOrder = Enum.SortOrder.LayoutOrder}, box)
	local items = {}
	o.draw = function()
		btn.Text = tostring(o.val)
		btn.Font = fonts and font(o.val) or w.font
		for i, v in items do
			v.BackgroundColor3 = i == o.val and w.col.hover or w.col.panel
			v.TextColor3 = i == o.val and w.col.hot or white
		end
	end
	for i, name in list do
		local v = mk('TextButton', {
			Size = UDim2.new(1, 0, 0, 24),
			BackgroundColor3 = col.panel,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Font = fonts and font(name) or w.font,
			TextSize = 14,
			TextColor3 = white,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = tostring(name),
			LayoutOrder = i
		}, box)
		mk('UIPadding', {PaddingLeft = UDim.new(0, 8)}, v)
		items[name] = v
		v.MouseButton1Click:Connect(function()
			hold.Visible = false
			arrow.Text = 'v'
			o:set(name)
		end)
	end
	btn.MouseButton1Click:Connect(function()
		hold.Visible = not hold.Visible
		arrow.Text = hold.Visible and '^' or 'v'
	end)
	o.draw()
end

function mod:rowcolor(o, row, n)
	local w = self.win
	local col = w.col
	local h, s, v = o.val:ToHSV()
	local swatch = mk('TextButton', {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -14, 0.5, 0),
		Size = UDim2.fromOffset(40, 16),
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = ''
	}, row)
	rnd(swatch, w.r)
	stk(swatch, col.line)
	local hex = mk('TextLabel', {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -62, 0.5, 0),
		Size = UDim2.fromOffset(70, 16),
		Font = w.font,
		TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = grey
	}, row)
	local pane = mk('Frame', {Size = UDim2.new(1, 0, 0, 104), BackgroundTransparency = 1, LayoutOrder = n, Visible = false}, self.ui.body)
	local sv = mk('Frame', {Position = UDim2.fromOffset(14, 4), Size = UDim2.fromOffset(170, 80), BorderSizePixel = 0}, pane)
	mk('UIGradient', {Transparency = NumberSequence.new(0, 1)}, mk('Frame', {Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0}, sv))
	mk('UIGradient', {Transparency = NumberSequence.new(1, 0), Rotation = 90}, mk('Frame', {Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(), BorderSizePixel = 0}, sv))
	local dot = mk('Frame', {AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(6, 6), BackgroundTransparency = 1, ZIndex = 3}, sv)
	mk('UIStroke', {Color = Color3.new(1, 1, 1), Thickness = 1}, dot)
	local hue = mk('Frame', {Position = UDim2.fromOffset(14, 90), Size = UDim2.fromOffset(170, 8), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0}, pane)
	mk('UIGradient', {Color = rainbow}, hue)
	local pin = mk('Frame', {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0, 0.5),
		Size = UDim2.new(0, 3, 1, 4),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
		ZIndex = 3
	}, hue)
	local field = mk('TextBox', {
		Position = UDim2.fromOffset(196, 4),
		Size = UDim2.fromOffset(84, 22),
		BackgroundColor3 = col.bg,
		BorderSizePixel = 0,
		ClearTextOnFocus = false,
		Font = w.font,
		TextSize = 13,
		TextColor3 = white,
		Text = ''
	}, pane)
	rnd(field, w.r)
	stk(field, col.line)
	local reset = mk('TextButton', {
		Position = UDim2.fromOffset(196, 32),
		Size = UDim2.fromOffset(84, 22),
		BackgroundColor3 = col.panel,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = w.font,
		TextSize = 13,
		TextColor3 = grey,
		Text = 'reset'
	}, pane)
	rnd(reset, w.r)

	local function show()
		local c = Color3.fromHSV(h, s, v)
		swatch.BackgroundColor3 = c
		hex.Text = '#'..c:ToHex():upper()
		field.Text = c:ToHex():upper()
		sv.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
		dot.Position = UDim2.fromScale(s, 1 - v)
		pin.Position = UDim2.fromScale(h, 0.5)
	end
	local function push()
		o:set(Color3.fromHSV(h, s, v))
		show()
	end
	o.draw = function()
		if Color3.fromHSV(h, s, v):ToHex() ~= o.val:ToHex() then
			h, s, v = o.val:ToHSV()
		end
		show()
	end
	show()
	local function grab(frame, func)
		local function apply()
			local m = uis:GetMouseLocation()
			local ax = clamp((m.X - frame.AbsolutePosition.X) / max(frame.AbsoluteSize.X, 1), 0, 1)
			local ay = clamp((m.Y - frame.AbsolutePosition.Y) / max(frame.AbsoluteSize.Y, 1), 0, 1)
			func(ax, ay)
			push()
		end
		mk('TextButton', {BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Text = '', ZIndex = 4}, frame).InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				w.slide = apply
				apply()
			end
		end)
	end
	grab(sv, function(ax, ay)
		s, v = ax, 1 - ay
	end)
	grab(hue, function(ax)
		h = min(ax, 0.999)
	end)
	field.FocusLost:Connect(function()
		local txt = field.Text:gsub('#', ''):gsub('%s', '')
		local suc, res = pcall(Color3.fromHex, txt)
		if suc and #txt == 6 then
			h, s, v = res:ToHSV()
			push()
		else
			show()
		end
	end)
	reset.MouseButton1Click:Connect(function()
		h, s, v = o.def:ToHSV()
		push()
	end)
	swatch.MouseButton1Click:Connect(function()
		pane.Visible = not pane.Visible
	end)
end

function mod:rowbox(o, row)
	local w = self.win
	local box = mk('TextBox', {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -14, 0.5, 0),
		Size = UDim2.new(0.5, 0, 0, 22),
		BackgroundColor3 = w.col.bg,
		BorderSizePixel = 0,
		ClearTextOnFocus = false,
		Font = w.font,
		TextSize = 13,
		TextColor3 = white,
		PlaceholderColor3 = grey,
		PlaceholderText = o.cfg.placeholder or '',
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = o.val
	}, row)
	rnd(box, w.r)
	mk('UIPadding', {PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6)}, box)
	local line = stk(box, w.col.line)
	o.draw = function()
		if not box:IsFocused() then
			box.Text = o.val
		end
	end
	box.Focused:Connect(function()
		line.Color = w.col.hot
	end)
	box.FocusLost:Connect(function()
		local txt = box.Text:gsub('^%s+', ''):gsub('%s+$', '')
		line.Color = w.col.line
		box.Text = txt
		o:set(txt)
	end)
end

function win:cfgs()
	local col, r = self.col, self.r
	self.path = self.dir..'/configs/'
	if makefolder and isfolder then
		for _, folder in {self.dir, self.dir..'/configs'} do
			if not isfolder(folder) then
				pcall(makefolder, folder)
			end
		end
	end
	self.cfgbtn = mk('TextButton', {
		Size = UDim2.new(1, 0, 0, 32),
		BackgroundColor3 = col.panel,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = self.font,
		TextSize = 14,
		TextColor3 = grey,
		Text = 'Configs',
		LayoutOrder = 999
	}, self.side)
	rnd(self.cfgbtn, r)
	self.cfg = mk('Frame', {Position = self.list.Position, Size = self.list.Size, BackgroundTransparency = 1, Visible = false}, self.main)
	self.cfgname = mk('TextBox', {
		Size = UDim2.new(1, -96, 0, 30),
		BackgroundColor3 = col.panel,
		BorderSizePixel = 0,
		ClearTextOnFocus = false,
		Font = self.font,
		TextSize = 14,
		TextColor3 = white,
		PlaceholderText = 'config name',
		PlaceholderColor3 = grey,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = ''
	}, self.cfg)
	rnd(self.cfgname, r)
	mk('UIPadding', {PaddingLeft = UDim.new(0, 8)}, self.cfgname)
	stk(self.cfgname, col.line)
	local save = mk('TextButton', {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -8, 0, 0),
		Size = UDim2.fromOffset(80, 30),
		BackgroundColor3 = col.acc,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = Enum.Font.ArialBold,
		TextSize = 14,
		TextColor3 = Color3.new(1, 1, 1),
		Text = 'save'
	}, self.cfg)
	rnd(save, r)
	self.status = mk('TextLabel', {
		Position = UDim2.fromOffset(2, 36),
		Size = UDim2.new(1, -10, 0, 18),
		BackgroundTransparency = 1,
		Font = self.font,
		TextSize = 13,
		TextColor3 = grey,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = ''
	}, self.cfg)
	self.files = mk('ScrollingFrame', {
		Position = UDim2.fromOffset(0, 60),
		Size = UDim2.new(1, -8, 1, -60),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 3,
		ScrollBarImageColor3 = col.acc,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y
	}, self.cfg)
	mk('UIListLayout', {Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.Name}, self.files)
	self.cfgbtn.MouseButton1Click:Connect(function()
		self:cfgpage()
	end)
	save.MouseButton1Click:Connect(function()
		local name = self:clean(self.cfgname.Text)
		if name == '' then
			return self:say('type a name first')
		end
		self.cfgname.Text = name
		local suc, res = self:save(name)
		self:say(suc and 'saved '..name or 'save failed: '..tostring(res))
		self:scan()
	end)
end

function win:say(txt)
	self.status.Text = txt
end

function win:clean(name)
	return (tostring(name or ''):gsub('[^%w%-_ ]', ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

function win:cfgpage()
	if self.find.Text ~= '' then
		self.find.Text = ''
	end
	for _, t in self.tabs do
		t.btn.BackgroundColor3 = self.col.panel
		t.btn.TextColor3 = grey
	end
	self.cfgbtn.BackgroundColor3 = self.col.card
	self.cfgbtn.TextColor3 = white
	self.list.Visible = false
	self.cfg.Visible = true
	self:scan()
end

function win:btn(row, txt, x, col)
	local b = mk('TextButton', {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, x, 0.5, 0),
		Size = UDim2.fromOffset(78, 24),
		BackgroundColor3 = self.col.panel,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = self.font,
		TextSize = 13,
		TextColor3 = col,
		Text = txt
	}, row)
	rnd(b, self.r)
	return b
end

function win:scan()
	for _, v in self.files:GetChildren() do
		if v:IsA('Frame') then
			v:Destroy()
		end
	end
	if not listfiles then
		return self:say('executor has no listfiles')
	end
	local suc, res = pcall(listfiles, self.dir..'/configs')
	if not suc or type(res) ~= 'table' then return end
	for _, file in res do
		local name = file:gsub('\\', '/'):match('([^/]+)%.json$')
		if not name then continue end
		local row = mk('Frame', {Name = name:lower(), Size = UDim2.new(1, 0, 0, 34), BackgroundColor3 = self.col.card, BorderSizePixel = 0}, self.files)
		rnd(row, self.r)
		mk('TextLabel', {
			Position = UDim2.fromOffset(12, 0),
			Size = UDim2.new(1, -276, 1, 0),
			BackgroundTransparency = 1,
			Font = self.font,
			TextSize = 15,
			TextColor3 = white,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = name
		}, row)
		local resave = self:btn(row, 'save', -182, self.col.acc)
		local load = self:btn(row, 'load', -96, white)
		local del = self:btn(row, 'delete', -10, grey)
		resave.MouseButton1Click:Connect(function()
			local ok, err = self:save(name)
			if not ok then
				return self:say('save failed: '..tostring(err))
			end
			self.cfgname.Text = name
			self:say('resaved '..name)
			resave.Text = 'saved'
			task.delay(1, function()
				if resave.Parent then
					resave.Text = 'save'
				end
			end)
		end)
		load.MouseButton1Click:Connect(function()
			local ok, err = self:load(name)
			if ok then
				self.cfgname.Text = name
			end
			self:say(ok and 'loaded '..name or 'could not load '..name..': '..tostring(err))
		end)
		local armed = false
		del.MouseButton1Click:Connect(function()
			if not armed then
				armed = true
				del.Text = 'sure?'
				del.TextColor3 = self.col.hot
				task.delay(2, function()
					if del.Parent then
						armed = false
						del.Text = 'delete'
						del.TextColor3 = grey
					end
				end)
				return
			end
			local path = self.path..name..'.json'
			if isfile(path) then
				pcall(delfile, path)
			end
			self:say('deleted '..name)
			self:scan()
		end)
	end
end

local function enc(v)
	return typeof(v) == 'Color3' and {color = v:ToHex()} or v
end

local function dec(v)
	if type(v) == 'table' and type(v.color) == 'string' then
		local suc, res = pcall(Color3.fromHex, v.color)
		return suc and res or nil
	end
	return v
end

function win:dump()
	local out = {ver = 1, accent = self.col.acc:ToHex(), mods = {}}
	for _, m in self.mods do
		local rec = {on = m.on, key = m.key and m.key.Name or false, opts = {}}
		for _, o in m.opts do
			rec.opts[o.name] = enc(o.val)
		end
		out.mods[m.name] = rec
	end
	return out
end

function win:apply(data)
	if type(data) ~= 'table' or type(data.mods) ~= 'table' then
		return false, 'not a config'
	end
	for _, m in self.mods do
		local rec = data.mods[m.name]
		if type(rec) ~= 'table' then continue end
		if type(rec.opts) == 'table' then
			for _, o in m.opts do
				local v = dec(rec.opts[o.name])
				if v ~= nil then
					o:set(v)
				end
			end
		end
		if rec.key == false then
			m.key = nil
		elseif type(rec.key) == 'string' then
			local suc, res = pcall(function()
				return Enum.KeyCode[rec.key]
			end)
			if suc then
				m.key = res
			end
		end
		if rec.on ~= nil then
			m:set(rec.on == true)
		end
	end
	self:redraw()
	return true
end

function win:save(name)
	if not writefile then
		return false, 'executor has no writefile'
	end
	name = self:clean(name)
	if name == '' then
		return false, 'empty name'
	end
	local suc, res = pcall(function()
		return http:JSONEncode(self:dump())
	end)
	if not suc then
		return false, res
	end
	return pcall(writefile, self.path..name..'.json', res)
end

function win:load(name)
	if not readfile then
		return false, 'executor has no readfile'
	end
	local path = self.path..self:clean(name)..'.json'
	if not isfile(path) then
		return false, 'no such file'
	end
	local suc, res = pcall(function()
		return http:JSONDecode(readfile(path))
	end)
	if not suc then
		return false, 'malformed json'
	end
	return self:apply(res)
end

function win:unload()
	if not self.alive then return end
	self.alive = false
	for _, m in self.mods do
		m:set(false)
	end
	for _, c in self.conns do
		c:Disconnect()
	end
	if self.fx then
		self.fx:Destroy()
	end
	self.gui:Destroy()
end

return lib
