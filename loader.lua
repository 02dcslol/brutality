local isfile = isfile or function(file)
	local suc, res = pcall(function()
		return readfile(file)
	end)
	return suc and res ~= nil and res ~= ''
end
local delfile = delfile or function(file)
	writefile(file, '')
end

local repo = 'https://raw.githubusercontent.com/02dcslol/brutality/main/'
local root = 'brutality'
local games = {
	[127823563508219] = {
		name = 'bedwars',
		dir = 'isreal',
		main = 'isreal.luau',
		assets = {'logo.png', 'glowblob.png', 'cape_default.png', 'redpack/up2.png', 'redpack/side2.png', 'redpack/dn.png'}
	}
}

if not games[game.PlaceId] then
	game:GetService('Players').LocalPlayer:Kick('Brutality: wrong game')
	return
end

local function get(path)
	local suc, res = pcall(function()
		return game:HttpGet(repo..path, true)
	end)
	if not suc or res:sub(1, 1) == '<' or res:find('^404') then
		return nil, res
	end
	return res
end

local function folder(path)
	local cur = ''
	for part in path:gmatch('[^/]+') do
		cur = cur == '' and part or cur..'/'..part
		if not isfolder(cur) then
			makefolder(cur)
		end
	end
end

local function fetch(src, dst)
	if not isfile(dst) then
		local res, err = get(src)
		if not res then
			error('[brutality] cant fetch '..src..': '..tostring(err))
		end
		folder(dst:match('^(.*)/[^/]+$') or root)
		writefile(dst, res)
	end
	return readfile(dst)
end

folder(root..'/libraries')

local info = games[game.PlaceId]

if not shared.BrutalityDev then
	local ver = get('version.txt')
	if ver then
		ver = ver:gsub('%s', '')
		if (isfile(root..'/version.txt') and readfile(root..'/version.txt') or '') ~= ver then
			if isfile(root..'/libraries/ui.luau') then
				delfile(root..'/libraries/ui.luau')
			end
			for _, v in games do
				if isfile(v.dir..'/'..v.main) then
					delfile(v.dir..'/'..v.main)
				end
			end
		end
		writefile(root..'/version.txt', ver)
	end
end

shared.brutality = {
	repo = repo,
	ui = function()
		return loadstring(fetch('libraries/ui.luau', root..'/libraries/ui.luau'), 'ui')()
	end
}

for _, v in info.assets do
	pcall(fetch, 'assets/'..info.name..'/'..v, info.dir..'/'..v)
end

return loadstring(fetch('games/'..info.name..'.luau', info.dir..'/'..info.main), info.name)()
