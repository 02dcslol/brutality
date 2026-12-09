--!nocheck
-- isreal client :: 1.8 Bedwars (Skypixel Minigames, PlaceId 127823563508219)

local VERSION = "0.2.0"

if getgenv().ISREAL and getgenv().ISREAL.unload then
    pcall(getgenv().ISREAL.unload)
end

local alive = true

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer
local ClientFolder = LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("Client")

local function need(container, name)
    local inst = container:FindFirstChild(name)
    if not inst then
        error("Brutality: missing module " .. tostring(name), 0)
    end
    local ok, mod = pcall(require, inst)
    if not ok then
        error("Brutality: require failed for " .. tostring(name) .. ": " .. tostring(mod), 0)
    end
    return mod
end

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Remotes = ReplicatedStorage:WaitForChild("Remotes")

local Others = need(ClientFolder, "Others")
local Controller = need(ClientFolder, "Controller")
local Interact = need(ClientFolder, "Interact")
local Inv = need(ClientFolder, "Inv")
local UIState = need(ClientFolder, "UIState")
local WorldRender = need(ClientFolder, "WorldRender")
local Sound = need(ClientFolder, "Sound")
local Particles = need(ClientFolder, "Particles")
local Hand = need(ClientFolder, "Hand")
local Subject = need(ClientFolder, "Subject")
local Body = need(ClientFolder, "Body")

local Blocks = need(Shared, "Blocks")
local Build = need(Shared, "Build")
local Items = need(Shared, "Items")
local Physics = need(Shared, "Physics")
local Teams = need(Shared, "Teams")
local Config = need(Shared, "Config")
local Map = need(Shared, "Map")
local Anim = need(Shared, "Anim")
local artIcon
do
    local ArtData = need(ClientFolder, "ArtData")
    local Assets = need(ClientFolder, "Assets")
    artIcon = function(img, key)
        local icon = key and ArtData.icons and ArtData.icons[key]
        if icon then
            img.Image = Assets.atlas_icons
            img.ImageRectOffset = Vector2.new(icon[1], icon[2])
            img.ImageRectSize = Vector2.new(64, 64)
            img.ResampleMode = Enum.ResamplerMode.Default
            return true
        end
        local item = key and ArtData.items and ArtData.items[key]
        if not item then
            img.Image = ""
            return false
        end
        local sc = ArtData.atlasScale or 1
        img.Image = Assets.atlas_items
        img.ImageRectOffset = Vector2.new(item[1] * sc, item[2] * sc)
        img.ImageRectSize = Vector2.new(16 * sc, 16 * sc)
        img.ResampleMode = Enum.ResamplerMode.Pixelated
        return true
    end
end

local BLOCK = Config.BLOCK
local TPS = Config.TPS
local MAX_HEALTH = 20

local World
do
    local ups = debug.getupvalues(Interact.start)
    for _, v in pairs(ups) do
        if type(v) == "table" then
            local ok, isWorld = pcall(function()
                return type(v.get) == "function" and type(v.edit) == "function" and type(v.raycast) == "function"
            end)
            if ok and isWorld then
                World = v
                break
            end
        end
    end
end
if not World then
    error("Brutality: could not resolve the client World instance", 0)
end

local BED_HEADS = { [63] = "n", [65] = "s", [67] = "e", [69] = "w" }
local BED_FEET = { [62] = true, [64] = true, [66] = true, [68] = true }

local HUD_ACCENT = Color3.fromRGB(96, 165, 250)

---------------------------------------------------------------------------
-- small helpers
---------------------------------------------------------------------------

local floor, abs, sqrt, atan2, rad, deg = math.floor, math.abs, math.sqrt, math.atan2, math.rad, math.deg
local clamp, min, max, huge = math.clamp, math.min, math.max, math.huge

local function teamColor(index)
    local entry = Teams.LIST[index]
    if not entry then
        return Color3.fromRGB(220, 220, 220)
    end
    local packed = Teams.COLORS[entry.code]
    if not packed then
        return Color3.fromRGB(220, 220, 220)
    end
    return Color3.fromRGB(floor(packed / 65536) % 256, floor(packed / 256) % 256, packed % 256)
end

local function teamLetter(index)
    local entry = Teams.LIST[index]
    return entry and entry.letter or "-"
end

local function matchState()
    local ok, v = pcall(function()
        local match = require(ClientFolder:WaitForChild("Subject")).match
        return match and match:GetAttribute("State")
    end)
    return ok and v or nil
end

local function inGame()
    return matchState() == "playing"
        and LocalPlayer:GetAttribute("Spectator") ~= true
        and LocalPlayer:GetAttribute("Dead") ~= true
end

local function myTeam()
    return LocalPlayer:GetAttribute("Team") or 0
end

local function localPos()
    local st = Controller.state()
    return st.x, st.y, st.z, st
end

local function dist3(ax, ay, az, bx, by, bz)
    local dx, dy, dz = ax - bx, ay - by, az - bz
    return sqrt(dx * dx + dy * dy + dz * dz)
end

-- Build.target requires the held object itself to carry `.block`, exactly like
-- the game's rightClick path (`v51 and v51.block`).
local function heldBlockItem()
    local held = Inv.held()
    if not held then
        return nil
    end
    if held.key == "water_bucket" or held.key == "tnt" or held.key == "sponge" then
        return nil
    end
    if held.block then
        return held
    end
    -- defensive: if Inv.held() ever hands back a bare slot, rebuild the field
    -- Build.target needs from the item definition instead of giving up.
    local def = Items.defs[held.key]
    if def and def.block then
        local merged = table.clone(held)
        merged.block = def.block
        merged.ladder = def.ladder
        return merged
    end
    return nil
end

local function findBlockSlot()
    for i = 1, 9 do
        local slot = Inv.slots[i]
        if slot and slot.key then
            local def = Items.defs[slot.key]
            if def and def.block and not def.ladder
                and slot.key ~= "water_bucket" and slot.key ~= "tnt" and slot.key ~= "sponge" then
                return i
            end
        end
    end
    return nil
end

local function entityPositions()
    local list = Others.positions()
    local st = Controller.state()
    list[#list + 1] = { st.x, st.y, st.z }
    return list
end

---------------------------------------------------------------------------
-- server-side rotation
---------------------------------------------------------------------------

-- Controller.send() packs the movement packet as a 21-byte buffer and fires
-- Remotes.Move every tick:
--   0 f32 x | 4 f32 y | 8 f32 z | 12 f32 yaw | 16 f32 pitch | 20 u8 flags
-- Modules request an angle during beforeTick; the namecall hook writes it into
-- that buffer on its way out. The local state, and therefore the camera, is
-- never touched.

local Aim = {
    pending = nil,
    last = nil,
    hooked = false,
    sent = 0,
    showBody = true,
}

local MoveRemote = Remotes:WaitForChild("Move")

local function wrapYaw(target, reference)
    return reference + ((target - reference + 180) % 360 - 180)
end

function Aim.request(yaw, pitch, priority)
    priority = priority or 1
    local cur = Aim.pending
    if cur and cur.priority > priority then
        return
    end
    local st = Controller.state()
    Aim.pending = {
        yaw = wrapYaw(yaw, st.yaw),
        pitch = clamp(pitch, -90, 90),
        priority = priority,
    }
end

function Aim.toward(fromX, fromY, fromZ, toX, toY, toZ)
    local dx, dy, dz = toX - fromX, toY - fromY, toZ - fromZ
    local flat = sqrt(dx * dx + dz * dz)
    return deg(atan2(-dx, dz)), -deg(atan2(dy, flat))
end

local hookState = getgenv().ISREAL_HOOKSTATE or {}
getgenv().ISREAL_HOOKSTATE = hookState

hookState.gameWindowOpen = function()
    local ok, v = pcall(UIState.anyExcept, "pointer", "chat")
    if ok then
        return v == true
    end
    return UIState.any()
end

hookState.inHubLobby = function()
    local ok, v = pcall(function()
        return Map.HUB == true and ReplicatedStorage.Match:GetAttribute("State") == "lobby"
    end)
    return ok and v == true
end

local HOOK_VERSION = 6

hookState.fly = nil
hookState.moveFilter = function()
    local fl = hookState.fakeLagDrop or function()
        return false
    end
    local nf = hookState.nofallMod
    local flyOn = hookState.flyMod and hookState.flyMod.enabled
    local hjAir = hookState.highJumpAir
    local mag = hookState.midAirMod
    local mbuf = hookState.moveBuf
    if mag and mag.enabled and mag.settings.desync == "Follow" and not mag.anchor
        and (hookState.midAirGhostOn or hookState.midAirThin) and not flyOn then
        local st = Controller.state()
        local ls = mag.fSent
        local cap = clamp(floor(mag.settings.followCap or 22), 4, 24)
        local floorY = mag.fFloor or (nf and nf.enabled and nf.sentY) or st.y
        local dropCap = clamp((nf and nf.settings.holdCap or 9) - 0.5, 2.5, 10.5)
        if floorY - st.y > dropCap then
            floorY = st.y
            mag.floorOverruns = (mag.floorOverruns or 0) + 1
        end
        mag.fFloor = floorY
        local sy = max(st.y, floorY)
        if (mag.fN or 0) < cap and (not ls or (st.x - ls[1]) ^ 2 + (st.z - ls[3]) ^ 2 >= 0.81 or sy - ls[2] >= 0.9) then
            if sy > st.y then
                if not mbuf then
                    mag.followHeld = (mag.followHeld or 0) + 1
                    return true
                end
                buffer.writef32(mbuf, 4, sy)
                mag.floorHeld = (mag.floorHeld or 0) + 1
            end
            mag.fFloor = sy
            mag.fN = (mag.fN or 0) + 1
            mag.fSent = { st.x, sy, st.z }
            mag.followSent = (mag.followSent or 0) + 1
            return false
        end
        mag.followHeld = (mag.followHeld or 0) + 1
        return true
    end
    if mag and mag.enabled and mag.anchor and mbuf and (hookState.midAirGhostOn or hookState.midAirThin or mag.catchup) and not flyOn then
        local a = mag.anchor
        local st = Controller.state()
        local sx, sy, sz = a[1], a[2], a[3]
        local ground = true
        if mag.catchup then
            local dx, dz = st.x - a[1], st.z - a[3]
            local d = sqrt(dx * dx + dz * dz)
            local step = mag.catchFirst and min(d, clamp(mag.settings.catchHop or 5.5, 0.5, 9)) or min(d, clamp(mag.settings.catchStep or 0.45, 0.1, 1))
            mag.catchFirst = nil
            if d <= step + 1e-3 then
                mag.anchor, mag.catchup = nil, nil
                mag.desyncLands = (mag.desyncLands or 0) + 1
                return fl(false)
            end
            a[1], a[3] = a[1] + dx / d * step, a[3] + dz / d * step
            sx, sz = a[1], a[3]
            ground = false
        end
        buffer.writef32(mbuf, 0, sx)
        buffer.writef32(mbuf, 4, sy)
        buffer.writef32(mbuf, 8, sz)
        local f = bit32.band(buffer.readu8(mbuf, 20), 0xF3)
        buffer.writeu8(mbuf, 20, ground and bit32.bor(f, 4) or f)
        mag.desynced = (mag.desynced or 0) + 1
        return false
    end
    local hjLanded = false
    if hjAir then
        local hj = hookState.highJumpMod
        if not (hj and hj.enabled) or Controller.state().onGround then
            hookState.highJumpAir = nil
            hjAir = nil
            hjLanded = true
            if hj and (hj.held or 0) > 0 and nf then
                nf.releasedAt = os.clock()
            end
            if hj then
                hj.held = 0
                hj.holding = nil
            end
        end
    end
    local flyLand = hookState.flyMod
    if flyLand and flyLand.enabled and flyLand.landHold then
        flyLand.landHeld = (flyLand.landHeld or 0) + 1
        return true
    end
    if flyLand and flyLand.enabled and hookState.flyHoldPacket then
        flyLand.fallHeldPackets = (flyLand.fallHeldPackets or 0) + 1
        return true
    end
    if hookState.landHold then
        local lst = Controller.state()
        if lst.onGround then
            hookState.landHold, hookState.landHeldN, hookState.landFrom = nil, nil, nil
            hookState.landReleasedAt = os.clock()
        else
            hookState.landHeldN = (hookState.landHeldN or 0) + 1
            hookState.landFrom = hookState.landFrom or { lst.x, lst.y, lst.z }
            local q = hookState.landFrom
            local dx, dy, dz = lst.x - q[1], lst.y - q[2], lst.z - q[3]
            if hookState.landHeldN <= 40 and sqrt(dx * dx + dy * dy + dz * dz) <= 8 then
                return true
            end
            hookState.landHold, hookState.landHeldN, hookState.landFrom = nil, nil, nil
            hookState.landReleasedAt = os.clock()
        end
    end
    local av = hookState.antiVoidMod
    if av and av.enabled and alive and not flyOn and av:holdCheck() then
        return true
    end
    local holdCap = nf and clamp(nf.settings.holdCap or 9, 3, 11) or 9
    local function holdFall(t, st, budget)
        local y = st.y
        t.peakY = max(t.peakY or y, y)
        t.sentY = t.sentY or y
        if (st.my or 0) < 0 and t.peakY - y > clamp(budget or 2.5, 0, 3) then
            if not t.holding then
                local okG, g = pcall(nf.landing, nf, st)
                local landY = okG and g and (g + 1) or nil
                if landY and t.sentY - landY <= holdCap then
                    t.holding = true
                else
                    nf.passed = (nf.passed or 0) + 1
                end
            end
            if t.holding and t.sentY - y < 11 then
                t.held = (t.held or 0) + 1
                nf.spoofed = (nf.spoofed or 0) + 1
                return true
            end
        end
        if t.holding then
            t.holding = nil
            nf.overruns = (nf.overruns or 0) + 1
        end
        t.held = 0
        t.sentY = y
        t.sentX, t.sentZ = st.x, st.z
        return false
    end
    if hjAir and nf and nf.enabled and alive and not flyOn then
        local hj = hookState.highJumpMod
        if hj.waterArmed then
            hj.held = 0
            return fl(false)
        end
        if holdFall(hj, Controller.state(), hj.settings.fallBudget) then
            return true
        end
        return fl(false)
    end
    if hjLanded and nf and nf.enabled and not flyOn then
        return fl(false)
    end
    if nf and nf.enabled and nf.settings.mode == 5 and alive and not flyOn and not hjAir then
        local st = Controller.state()
        local y = st.y
        if st.onGround or LocalPlayer:GetAttribute("Dead") == true then
            local landing = nf.peakY ~= nil
            if landing and (nf.held or 0) > 0 then
                nf.releasedAt = os.clock()
            end
            nf.peakY, nf.sentY, nf.held, nf.holding = nil, nil, 0, nil
            if landing then
                return fl(false)
            end
        else
            if holdFall(nf, st, nf.settings.fallBudget) then
                return true
            end
            return fl(true)
        end
    end
    local mod
    local fly = hookState.flyMod
    if fly and fly.enabled and fly.onTopNow then
        fly.accFall, fly.sentFallY = 0, fly.holdY
        fly.groundSent = (fly.groundSent or 0) + 1
        return fl(false)
    end
    if fly and fly.enabled then
        if (fly.settings.spoof or 1) > 1 then
            mod = fly
        end
    else
        local sp = hookState.speed3 or hookState.speed2
        if sp and sp.enabled and (sp.settings.spoof or 1) > 1 and not hjAir then
            mod = sp
        end
    end
    if not mod then
        return fl(not flyOn and not hjAir)
    end
    mod.moveN = (mod.moveN or 0) + 1
    if mod.moveN % mod.settings.spoof ~= 0 then
        mod.moveDropped = (mod.moveDropped or 0) + 1
        return true
    end
    mod.moveSent = (mod.moveSent or 0) + 1
    return fl(mod ~= fly)
end

hookState.moveBudget = hookState.moveBudget or { used = 0 }
hookState.BUDGET_RATE, hookState.BUDGET_BURST, hookState.BUDGET_OFFSET = 0.5, 11, 6
hookState.packetOffsetBase = function()
    local ox, oy, oz = 0, 0, 0
    local m = hookState.reachMod
    if m and m.enabled and m.offX * m.offX + m.offZ * m.offZ >= 1e-6 then
        ox, oz = m.offX, m.offZ
    end
    local dg = hookState.dodgeMod
    if dg and dg.enabled then
        ox, oz = ox + dg.offX, oz + dg.offZ
    end
    local rb = hookState.remoteBuyMod
    if rb and (rb.offX ~= 0 or rb.offZ ~= 0) then
        ox, oz = ox + rb.offX, oz + rb.offZ
    end
    local cr = hookState.combatReachMod
    if cr and cr.enabled and (cr.offX ~= 0 or cr.offZ ~= 0) then
        ox, oz = ox + cr.offX, oz + cr.offZ
    end
    local fd = hookState.flagDetectMod
    if fd and fd.enabled and fd.catching then
        ox, oy, oz = ox + fd.cox, fd.coy, oz + fd.coz
    end
    return ox, oy, oz
end
hookState.packetOffset = function()
    local ox, oy, oz = hookState.packetOffsetBase()
    local nk = hookState.nukerMod
    if nk and nk.enabled and (nk.offX ~= 0 or nk.offY ~= 0 or nk.offZ ~= 0) then
        ox, oy, oz = ox + nk.offX, oy + nk.offY, oz + nk.offZ
    end
    return ox, oy, oz
end
hookState.packetAccount = function(drop)
    local b = hookState.moveBudget
    if drop then
        b.dropped = (b.dropped or 0) + 1
        return
    end
    local st = Controller.state()
    local ox, oy, oz = hookState.packetOffset()
    local px, pz = st.x + ox, st.z + oz
    b.sx, b.sy, b.sz, b.sn = px, st.y + oy, pz, (b.sn or 0) + 1
    local disp = b.lx and sqrt((px - b.lx) ^ 2 + (pz - b.lz) ^ 2) or 0
    if disp > 12 then
        disp = 0
    end
    b.used = clamp(b.used + disp - hookState.BUDGET_RATE, 0, hookState.BUDGET_BURST + 4)
    b.lx, b.lz = px, pz
    b.cx, b.cz = st.x, st.z
    b.last = disp
    b.spent = 0
end
hookState.offsetAllowance = function()
    local b = hookState.moveBudget
    local st = Controller.state()
    local real = b.cx and sqrt((st.x - b.cx) ^ 2 + (st.z - b.cz) ^ 2) or 0
    local free = hookState.BUDGET_RATE + max(0, hookState.BUDGET_OFFSET - b.used)
    return max(0, free - real - (b.spent or 0) - 0.05)
end
hookState.spendOffset = function(d)
    local b = hookState.moveBudget
    b.spent = (b.spent or 0) + d
end
if not hookState.budgetTpConn then
    hookState.budgetTpConn = Remotes.Teleport.OnClientEvent:Connect(function(x, y, z)
        local b = hookState.moveBudget
        if b then
            b.used = hookState.BUDGET_BURST or 11
            b.setbacks = (b.setbacks or 0) + 1
            if type(x) == "number" and type(z) == "number" then
                b.lx, b.lz = x, z
            end
        end
    end)
end
hookState.findMoveBuf = function()
    local b = hookState.moveBuf
    if typeof(b) == "buffer" and buffer.len(b) == 21 then
        return b
    end
    if not (getgc and getupvalues and islclosure) then
        return nil
    end
    for _, f in ipairs(getgc()) do
        if type(f) == "function" and islclosure(f) then
            local ok, ups = pcall(getupvalues, f)
            if ok then
                for _, v in pairs(ups) do
                    if typeof(v) == "buffer" and buffer.len(v) == 21 then
                        hookState.moveBuf = v
                        return v
                    end
                end
            end
        end
    end
    return nil
end
task.spawn(function()
    pcall(hookState.findMoveBuf)
end)
do
    local core = hookState.moveFilter
    hookState.moveFilter = function()
        local drop = core()
        pcall(hookState.packetAccount, drop)
        return drop
    end
end

local function installMoveHook()
    hookState.aim = nil
    hookState.aim2 = Aim
    if hookState.version == HOOK_VERSION then
        Aim.hooked = true
        return true
    end
    if not (hookmetamethod and getnamecallmethod and newcclosure) then
        warn("[Brutality] executor has no namecall hook; rotations stay client-side only")
        return false
    end
    local moveRemote = MoveRemote
    local original
    original = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
        if self ~= moveRemote then
            return original(self, ...)
        end
        local method = getnamecallmethod()
        if method == "FireServer" then
            local filter = hookState.moveFilter
            if filter then
                local ok, drop = pcall(filter)
                if ok and drop then
                    return nil
                end
            end
            local aim = hookState.aim2
            if aim then
                local buf = ...
                local req = aim.pending
                aim.packets = (aim.packets or 0) + 1
                if req and typeof(buf) == "buffer" and buffer.len(buf) >= 20 then
                    buffer.writef32(buf, 12, req.yaw)
                    buffer.writef32(buf, 16, req.pitch)
                    aim.last = req
                    aim.sent = aim.sent + 1
                else
                    aim.last = nil
                end
            end
        end
        if setnamecallmethod then
            setnamecallmethod(method)
        end
        return original(self, ...)
    end))
    hookState.version = HOOK_VERSION
    hookState.installed = true
    Aim.hooked = true
    return true
end

local function installBodyRotation()
    hookState.aim2 = Aim
    if hookState.bodyHooked then
        return
    end
    local localAnim = Controller.anim()
    local origTick = Anim.tick
    local origDraw = Body.draw
    hookState.origAnimTick = origTick
    hookState.origBodyDraw = origDraw
    Anim.tick = function(state, dx, dz, yaw, ...)
        local aim = hookState.aim2
        local req = aim and aim.pending
        if state == localAnim and req and aim.showBody then
            yaw = req.yaw
        end
        return origTick(state, dx, dz, yaw, ...)
    end
    Body.draw = function(body, anim, alpha, x, y, z, yaw, pitch, ...)
        local aim = hookState.aim2
        local req = aim and aim.pending
        if anim == localAnim and req and aim.showBody then
            yaw, pitch = req.yaw, req.pitch
        end
        return origDraw(body, anim, alpha, x, y, z, yaw, pitch, ...)
    end
    hookState.bodyHooked = true
end

---------------------------------------------------------------------------
-- drawing pools
---------------------------------------------------------------------------

local Pool = {}
Pool.__index = Pool

function Pool.new(kind, setup)
    return setmetatable({ kind = kind, setup = setup, items = {}, used = 0 }, Pool)
end

function Pool:get()
    self.used = self.used + 1
    local item = self.items[self.used]
    if not item then
        item = Drawing.new(self.kind)
        if self.setup then
            self.setup(item)
        end
        self.items[self.used] = item
    end
    item.Visible = true
    return item
end

function Pool:finish()
    for i = self.used + 1, #self.items do
        self.items[i].Visible = false
    end
    self.used = 0
end

function Pool:destroy()
    for _, item in ipairs(self.items) do
        pcall(function()
            item:Remove()
        end)
    end
    self.items = {}
    self.used = 0
end

local pools = {}

local function makePool(name, kind, setup)
    local p = Pool.new(kind, setup)
    pools[name] = p
    return p
end

local camera = workspace.CurrentCamera

local function toScreen(bx, by, bz)
    local point, onScreen = camera:WorldToViewportPoint(Vector3.new(bx * BLOCK, by * BLOCK, bz * BLOCK))
    return point.X, point.Y, point.Z, onScreen
end

local function boxFromCorners(corners)
    local cf = camera.CFrame
    local vp = camera.ViewportSize
    local vw, vh = vp.X, vp.Y
    local f = (vh * 0.5) / math.tan(math.rad(camera.FieldOfView) * 0.5)
    local near = 0.15
    local pts = {}
    for i, c in ipairs(corners) do
        pts[i] = cf:PointToObjectSpace(Vector3.new(c[1] * BLOCK, c[2] * BLOCK, c[3] * BLOCK))
    end
    local minX, minY, maxX, maxY = huge, huge, -huge, -huge
    local any = false
    local function add(p)
        local d = -p.Z
        local sx = vw * 0.5 + p.X / d * f
        local sy = vh * 0.5 - p.Y / d * f
        if sx < minX then minX = sx end
        if sy < minY then minY = sy end
        if sx > maxX then maxX = sx end
        if sy > maxY then maxY = sy end
        any = true
    end
    local n = #pts
    for i = 1, n do
        local a = pts[i]
        if -a.Z >= near then
            add(a)
        end
        for j = i + 1, n do
            local b = pts[j]
            local da, db = -a.Z - near, -b.Z - near
            if (da >= 0) ~= (db >= 0) then
                add(a:Lerp(b, da / (da - db)))
            end
        end
    end
    if not any then
        return nil
    end
    minX, maxX = clamp(minX, -vw, vw * 2), clamp(maxX, -vw, vw * 2)
    minY, maxY = clamp(minY, -vh, vh * 2), clamp(maxY, -vh, vh * 2)
    if maxX < 0 or minX > vw or maxY < 0 or minY > vh then
        return nil
    end
    return minX, minY, maxX - minX, maxY - minY
end

---------------------------------------------------------------------------
-- module registry
---------------------------------------------------------------------------

local Modules = {}
local ModuleOrder = {}
local KeyMap = {}

local function register(def)
    def.enabled = def.enabled or false
    Modules[def.name] = def
    ModuleOrder[#ModuleOrder + 1] = def
    if def.key then
        KeyMap[def.key] = def
    end
    return def
end

local hudDirty = true
local configChanged = function() end

local function setEnabled(mod, on)
    if mod.enabled == on then
        return
    end
    if not on and mod.beforeDisable and alive then
        local ok, defer = pcall(mod.beforeDisable, mod)
        if ok and defer then
            return
        end
    end
    mod.enabled = on
    hudDirty = true
    configChanged()
    if on then
        if mod.onEnable then
            local ok, err = pcall(mod.onEnable, mod)
            if not ok then
                warn("[Brutality] " .. mod.name .. " enable error: " .. tostring(err))
            end
        end
    else
        if mod.onDisable then
            local ok, err = pcall(mod.onDisable, mod)
            if not ok then
                warn("[Brutality] " .. mod.name .. " disable error: " .. tostring(err))
            end
        end
    end
end

hookState.setModuleEnabled = function(name, on)
    local m = Modules[name]
    if m then
        setEnabled(m, on)
    end
end

local function announceToggle(mod)
    local on = mod.enabled
    local chatModule = ClientFolder:FindFirstChild("Chat")
    if chatModule then
        local S = "\u{A7}"
        local line = S .. "4[" .. S .. "cB" .. S .. "4] " .. S .. "f" .. mod.name .. ": " .. (on and (S .. "aON") or (S .. "cOFF"))
        local sent = false
        task.spawn(function()
            sent = pcall(function()
                require(chatModule).add(line)
            end)
        end)
        if sent then
            return
        end
    end
    local rich = string.format(
        '<font color="#aa0000">[</font><font color="#ff5555">B</font><font color="#aa0000">]</font> <font color="#ffffff">%s:</font> <font color="%s">%s</font>',
        mod.name, on and "#55ff55" or "#ff5555", on and "ON" or "OFF")
    local shown = pcall(function()
        local channels = game:GetService("TextChatService"):FindFirstChild("TextChannels")
        local channel = channels and (channels:FindFirstChild("RBXSystem") or channels:FindFirstChild("RBXGeneral")
            or channels:FindFirstChildWhichIsA("TextChannel"))
        channel:DisplaySystemMessage(rich)
    end)
    if not shown then
        pcall(function()
            game:GetService("StarterGui"):SetCore("ChatMakeSystemMessage", {
                Text = string.format("[B] %s: %s", mod.name, on and "ON" or "OFF"),
                Color = on and Color3.fromRGB(85, 255, 85) or Color3.fromRGB(255, 85, 85),
                Font = Enum.Font.SourceSansBold,
            })
        end)
    end
end

local function toggle(mod)
    if mod.lobbyHeld then
        mod.lobbyHeld = nil
        configChanged()
        hudDirty = true
        announceToggle(mod)
        return
    end
    setEnabled(mod, not mod.enabled)
    announceToggle(mod)
end

---------------------------------------------------------------------------
-- HUD : watermark + arraylist
---------------------------------------------------------------------------

local GuiService = game:GetService("GuiService")
local TextService = game:GetService("TextService")

local gui = Instance.new("ScreenGui")
gui.Name = "isreal_hud"
gui.ResetOnSpawn = false
gui.DisplayOrder = 1000
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
if gethui then
    gui.Parent = gethui()
else
    gui.Parent = game:GetService("CoreGui")
end
-- gethui() is RobloxGui, which is already inset-shifted; ignoring the inset again
-- pushes the whole hud off the top of the screen.
gui.IgnoreGuiInset = false

local HUD = {
    anim = setmetatable({}, { __mode = "k" }),
    list = {},
    side = "right",
    userScale = 1,
    scale = 1,
    visible = true,
}

local BASE = {
    margin = 6,
    wmText = 22,
    wmSup = 11,
    rowText = 17,
    rowHeight = 16,
    rowPad = 2,
    shadow = 1,
}

local Theme = {
    name = "Brutality",
    tag = "2.5",
    font = Enum.Font.Arial,
    red = Color3.fromRGB(186, 0, 0),
    dark = Color3.fromRGB(92, 0, 0),
    grey = "#8f8f8f",
    shadow = Color3.fromRGB(28, 4, 4),
    hot = Color3.fromRGB(230, 30, 30),
}

local function computeScale()
    local vy = camera.ViewportSize.Y
    if vy <= 0 then
        return HUD.userScale
    end
    return clamp(vy / 1080, 0.8, 1.4) * HUD.userScale
end

local function unit(key)
    return floor(BASE[key] * HUD.scale + 0.5)
end

local function corner(parent, r)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, r)
    c.Parent = parent
    return c
end

local function hudLabel(parent)
    local l = Instance.new("TextLabel")
    l.BackgroundTransparency = 1
    l.BorderSizePixel = 0
    l.Font = Theme.font
    l.TextColor3 = Theme.red
    l.TextStrokeTransparency = 1
    l.TextYAlignment = Enum.TextYAlignment.Center
    l.ZIndex = 2
    l.Parent = parent
    local sh = Instance.new("TextLabel")
    sh.Name = "shadow"
    sh.BackgroundTransparency = 1
    sh.BorderSizePixel = 0
    sh.Font = Theme.font
    sh.TextColor3 = Theme.shadow
    sh.TextTransparency = 0.15
    sh.TextStrokeTransparency = 1
    sh.ZIndex = 1
    sh.Parent = parent
    return l, sh
end

local function syncShadow(l, sh, plain)
    local off = max(1, unit("shadow"))
    sh.AnchorPoint = l.AnchorPoint
    sh.Position = l.Position + UDim2.fromOffset(off, off)
    sh.Size = l.Size
    sh.TextSize = l.TextSize
    sh.TextXAlignment = l.TextXAlignment
    sh.TextYAlignment = l.TextYAlignment
    sh.Text = plain
    sh.Visible = l.Visible
end

local watermark = Instance.new("Frame")
watermark.Name = "watermark"
watermark.BackgroundTransparency = 1
watermark.BorderSizePixel = 0
watermark.Parent = gui

local wmText, wmTextShadow = hudLabel(watermark)
wmText.TextXAlignment = Enum.TextXAlignment.Left
wmText.Text = Theme.name

local wmSup, wmSupShadow = hudLabel(watermark)
wmSup.TextXAlignment = Enum.TextXAlignment.Left
wmSup.TextYAlignment = Enum.TextYAlignment.Top
wmSup.Text = Theme.tag

HUD.logo = Instance.new("ImageLabel")
HUD.logo.Name = "logo"
HUD.logo.BackgroundTransparency = 1
HUD.logo.BorderSizePixel = 0
HUD.logo.ScaleType = Enum.ScaleType.Fit
HUD.logo.ZIndex = 2
HUD.logo.Visible = false
HUD.logo.Parent = watermark
pcall(function()
    if isfile and getcustomasset and isfile("isreal/logo.png") then
        HUD.logoId = getcustomasset("isreal/logo.png")
        HUD.logo.Image = HUD.logoId
    end
end)

local arrayHolder = Instance.new("Frame")
arrayHolder.Name = "arraylist"
arrayHolder.BackgroundTransparency = 1
arrayHolder.Parent = gui

local rowCache = {}

local function getRow(i)
    local row = rowCache[i]
    if row then
        return row
    end
    local label, shadow = hudLabel(arrayHolder)
    label.Name = "row"
    label.RichText = true
    local bg = Instance.new("Frame")
    bg.Name = "rowBg"
    bg.BackgroundColor3 = Color3.fromRGB(10, 8, 8)
    bg.BackgroundTransparency = 1
    bg.BorderSizePixel = 0
    bg.ZIndex = 0
    bg.Parent = arrayHolder
    local strip = Instance.new("Frame")
    strip.Name = "strip"
    strip.BorderSizePixel = 0
    strip.BackgroundTransparency = 1
    strip.Size = UDim2.new(0, 2, 1, 0)
    strip.ZIndex = 0
    strip.Parent = bg
    row = { label = label, shadow = shadow, bg = bg, strip = strip }
    rowCache[i] = row
    return row
end

local function measure(text, size, font)
    local ok, v = pcall(function()
        return TextService:GetTextSize(text, size, font, Vector2.new(1e4, 1e4)).X
    end)
    if ok then
        return v
    end
    return #text * size * 0.55
end

local function richEscape(s)
    return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function refreshArraylist()
    HUD.scale = computeScale()

    local inset = GuiService:GetGuiInset()
    local margin = unit("margin")
    local topPad = margin + (gui.Parent.Name == "RobloxGui" and inset.Y or 0)
    local wmSize = unit("wmText")
    local supSize = unit("wmSup")
    local rowH = unit("rowHeight")
    local rowPad = unit("rowPad")
    local textSize = unit("rowText")
    local left = HUD.side == "left"

    local nameW = measure(Theme.name, wmSize, Theme.font)
    local supW = measure(Theme.tag, supSize, Theme.font)
    local ifs = Modules.Interface and Modules.Interface.settings or {}
    local wmX, wmY = ifs.wmX or 0, ifs.wmY or 0
    local arrX, arrY = ifs.arrX or 0, ifs.arrY or 0
    wmText.Font, wmTextShadow.Font, wmSup.Font, wmSupShadow.Font = Theme.font, Theme.font, Theme.font, Theme.font
    local logoOn = ifs.logo ~= false and HUD.logoId ~= nil
    local logoW = logoOn and floor(wmSize * 1.35 + 0.5) or 0
    local textX = logoOn and logoW + 3 or 0
    HUD.logo.Visible = logoOn
    if logoOn then
        HUD.logo.Size = UDim2.new(0, logoW, 0, logoW)
        HUD.logo.Position = UDim2.new(0, 0, 0.5, 0)
        HUD.logo.AnchorPoint = Vector2.new(0, 0.5)
        HUD.logo.ImageTransparency = clamp(ifs.logoAlpha or 0, 0, 0.9)
    end
    watermark.Visible = HUD.visible
    watermark.Position = UDim2.new(0, margin + wmX, 0, topPad + wmY)
    watermark.Size = UDim2.new(0, textX + nameW + supW + 4, 0, wmSize + 2)
    wmText.Position = UDim2.new(0, textX, 0, 0)
    wmText.Size = UDim2.new(0, nameW + 2, 1, 0)
    wmText.TextSize = wmSize
    wmSup.Position = UDim2.new(0, textX + nameW + 2, 0, -1)
    wmSup.Size = UDim2.new(0, supW + 2, 0, supSize + 2)
    wmSup.TextSize = supSize
    syncShadow(wmText, wmTextShadow, Theme.name)
    syncShadow(wmSup, wmSupShadow, Theme.tag)
    wmText.TextColor3 = Theme.red
    wmSup.TextColor3 = Theme.red

    if left then
        arrayHolder.AnchorPoint = Vector2.new(0, 0)
        arrayHolder.Position = UDim2.new(0, margin + arrX, 0, topPad + wmSize + rowPad * 3 + arrY)
    else
        arrayHolder.AnchorPoint = Vector2.new(1, 0)
        arrayHolder.Position = UDim2.new(1, -margin + arrX, 0, topPad + arrY)
    end
    arrayHolder.Size = UDim2.new(0, 1, 0, 1)

    local active = {}
    for _, mod in ipairs(ModuleOrder) do
        local st = HUD.anim[mod]
        if mod.enabled or (st and st.a > 0) then
            local suffix = mod.tag and mod.tag(mod) or nil
            if suffix == "" then
                suffix = nil
            end
            local plain = suffix and (mod.name .. " - " .. suffix) or mod.name
            active[#active + 1] = {
                mod = mod,
                suffix = suffix,
                width = floor(measure(plain, textSize, Theme.font) + 0.5) + rowPad * 2,
            }
        end
    end
    table.sort(active, function(a, b)
        if a.width == b.width then
            return a.mod.name < b.mod.name
        end
        return a.width > b.width
    end)

    for i, entry in ipairs(active) do
        local row = getRow(i)
        local label = row.label
        entry.row = row
        local st = HUD.anim[entry.mod]
        if not st then
            st = { a = 0 }
            HUD.anim[entry.mod] = st
        end
        entry.st = st
        label.Visible = HUD.visible
        label.AnchorPoint = left and Vector2.new(0, 0) or Vector2.new(1, 0)
        label.Size = UDim2.new(0, entry.width, 0, rowH)
        label.TextXAlignment = left and Enum.TextXAlignment.Left or Enum.TextXAlignment.Right
        label.TextSize = textSize
        label.Font = Theme.font
        row.shadow.Font = Theme.font
        row.bg.AnchorPoint = label.AnchorPoint
        row.bg.Size = UDim2.new(0, entry.width + 6, 0, rowH)
        row.bg.Visible = HUD.visible and ifs.background ~= false
        row.strip.AnchorPoint = left and Vector2.new(0, 0) or Vector2.new(1, 0)
        row.strip.Position = left and UDim2.new(0, 0, 0, 0) or UDim2.new(1, 0, 0, 0)
        if entry.suffix then
            label.Text = richEscape(entry.mod.name)
                .. '<font color="' .. Theme.grey .. '"> - ' .. richEscape(tostring(entry.suffix)) .. "</font>"
            syncShadow(label, row.shadow, entry.mod.name .. " - " .. tostring(entry.suffix))
        else
            label.Text = richEscape(entry.mod.name)
            syncShadow(label, row.shadow, entry.mod.name)
        end
    end
    HUD.list = active
    HUD.rowCount = #active
    for i = #active + 1, #rowCache do
        rowCache[i].label.Visible = false
        rowCache[i].shadow.Visible = false
        rowCache[i].bg.Visible = false
    end
    if ifs.textShadow == false then
        wmTextShadow.Visible = false
        wmSupShadow.Visible = false
    end
end

local boxSmooth = {}

local function drawnPos(rec)
    local d = rec.drawn
    if type(d) == "table" and type(d.x) == "number" then
        return d.x, d.y, d.z
    end
    return rec.x, rec.y, rec.z
end

local function smoothBox(key, bx, by, bw, bh)
    local prev = boxSmooth[key]
    local now = os.clock()
    if not prev or now - prev.t > 0.25 then
        boxSmooth[key] = { w = bw, h = bh, t = now }
        return bx, by, bw, bh
    end
    local a = 1 - math.exp(-(now - prev.t) * 22)
    prev.w = prev.w + (bw - prev.w) * a
    prev.h = prev.h + (bh - prev.h) * a
    prev.t = now
    local cx, bottom = bx + bw * 0.5, by + bh
    return floor(cx - prev.w * 0.5 + 0.5), floor(bottom - prev.h + 0.5), floor(prev.w + 0.5), floor(prev.h + 0.5)
end

---------------------------------------------------------------------------
-- module : PlayerESP
---------------------------------------------------------------------------

local espBoxPool = makePool("espBox", "Square", function(d)
    d.Thickness = 1
    d.Filled = false
    d.Transparency = 1
    d.Color = Color3.fromRGB(255, 255, 255)
end)
local espOutlinePool = makePool("espOutline", "Square", function(d)
    d.Thickness = 3
    d.Filled = false
    d.Transparency = 0.6
    d.Color = Color3.fromRGB(0, 0, 0)
end)
local espNamePool = makePool("espName", "Text", function(d)
    d.Size = 13
    d.Center = true
    d.Outline = true
    d.Transparency = 1
    d.Color = Color3.fromRGB(255, 255, 255)
end)
local espHpBgPool = makePool("espHpBg", "Square", function(d)
    d.Thickness = 1
    d.Filled = true
    d.Transparency = 0.65
    d.Color = Color3.fromRGB(10, 10, 12)
end)
local espHpPool = makePool("espHp", "Square", function(d)
    d.Thickness = 1
    d.Filled = true
    d.Transparency = 1
end)
local espTracerPool = makePool("espTracer", "Line", function(d)
    d.Thickness = 1
    d.Transparency = 0.8
end)

local PlayerESP = register({
    name = "PlayerESP",
    category = "Visual",
    key = Enum.KeyCode.X,
    settings = {
        box = true,
        name = true,
        health = true,
        tracer = false,
        teamCheck = true,
        range = 150,
        teamColors = true,
        enemy = Color3.fromRGB(240, 90, 110),
        friend = Color3.fromRGB(110, 230, 140),
        target = Color3.fromRGB(255, 215, 90),
    },
    tag = function(self)
        return self.settings.teamCheck and "enemy" or "all"
    end,
})

local killauraTargetId = nil

function PlayerESP.onDisable(self)
    for _, p in ipairs({ espBoxPool, espOutlinePool, espNamePool, espHpBgPool, espHpPool, espTracerPool }) do
        p:finish()
    end
end

function PlayerESP.onRender(self)
    local s = self.settings
    local mx, my, mz = localPos()
    local mine = myTeam()
    local viewport = camera.ViewportSize
    local tracerOrigin = Vector2.new(viewport.X * 0.5, viewport.Y)

    for _, rec in ipairs(Others.list()) do
        local player = rec.player
        local hidden = rec.dead or (player and player:GetAttribute("Spectator") == true)
        local theirTeam = player and (player:GetAttribute("Team") or 0) or 0
        local friendly = mine ~= 0 and theirTeam == mine
        local d = dist3(mx, my, mz, rec.x, rec.y, rec.z)

        if not hidden and d <= s.range and not (s.teamCheck and friendly) then
            local hw = Physics.HALF_W
            local h = Physics.HEIGHT
            local x, y, z = drawnPos(rec)
            local corners = {
                { x - hw, y, z - hw }, { x + hw, y, z - hw },
                { x - hw, y, z + hw }, { x + hw, y, z + hw },
                { x - hw, y + h, z - hw }, { x + hw, y + h, z - hw },
                { x - hw, y + h, z + hw }, { x + hw, y + h, z + hw },
            }
            local bx, by, bw, bh = boxFromCorners(corners)
            if bx then
                bx, by, bw, bh = smoothBox("p" .. rec.id, bx, by, bw, bh)
                local colour = (s.teamColors and theirTeam ~= 0) and teamColor(theirTeam)
                    or (friendly and s.friend or s.enemy)
                if rec.id == killauraTargetId then
                    colour = s.target
                end

                if s.box then
                    local outline = espOutlinePool:get()
                    outline.Position = Vector2.new(bx, by)
                    outline.Size = Vector2.new(bw, bh)
                    local box = espBoxPool:get()
                    box.Position = Vector2.new(bx, by)
                    box.Size = Vector2.new(bw, bh)
                    box.Color = colour
                end

                if s.health and player then
                    local hp = clamp((player:GetAttribute("Health") or MAX_HEALTH) / MAX_HEALTH, 0, 1)
                    local bg = espHpBgPool:get()
                    bg.Position = Vector2.new(bx - 6, by)
                    bg.Size = Vector2.new(3, bh)
                    local bar = espHpPool:get()
                    bar.Position = Vector2.new(bx - 6, by + bh * (1 - hp))
                    bar.Size = Vector2.new(3, bh * hp)
                    bar.Color = Color3.fromRGB(floor(255 * (1 - hp)), floor(220 * hp), 70)
                end

                if s.name then
                    local label = espNamePool:get()
                    local who = player and player.Name or ("#" .. tostring(rec.id))
                    local letter = theirTeam ~= 0 and ("[" .. teamLetter(theirTeam) .. "] ") or ""
                    label.Text = letter .. who .. "  " .. floor(d) .. "m"
                    label.Position = Vector2.new(bx + bw * 0.5, by - 16)
                    label.Color = colour
                end

                if s.tracer then
                    local line = espTracerPool:get()
                    line.From = tracerOrigin
                    line.To = Vector2.new(bx + bw * 0.5, by + bh)
                    line.Color = colour
                end
            end
        end
    end

    espBoxPool:finish()
    espOutlinePool:finish()
    espNamePool:finish()
    espHpBgPool:finish()
    espHpPool:finish()
    espTracerPool:finish()
end

---------------------------------------------------------------------------
-- module : BedESP
---------------------------------------------------------------------------

local bedLinePool = makePool("bedLine", "Line", function(d)
    d.Thickness = 2
    d.Transparency = 1
end)
local bedTextPool = makePool("bedText", "Text", function(d)
    d.Size = 13
    d.Center = true
    d.Outline = true
    d.Transparency = 1
end)

local BedESP = register({
    name = "BedESP",
    category = "Visual",
    key = Enum.KeyCode.N,
    settings = {
        radius = 100,
        yBand = 14,
        cellsPerFrame = 2000,
        rescanSeconds = 8,
        text = true,
        teamCheck = true,
        teamColors = true,
        bed = Color3.fromRGB(255, 120, 200),
    },
    beds = {},
    scan = nil,
    lastScan = 0,
    tag = function(self)
        local n = 0
        for _ in pairs(self.beds) do
            n = n + 1
        end
        return n .. " found"
    end,
})

function BedESP.onEnable(self)
    self.beds = {}
    self.scan = nil
    self.lastScan = 0
end

local function bedKey(x, y, z)
    return x .. ":" .. y .. ":" .. z
end

function BedESP.startScan(self)
    local mx, my, mz = localPos()
    local r = self.settings.radius
    local yb = self.settings.yBand
    self.scan = {
        x0 = floor(mx - r), x1 = floor(mx + r),
        y0 = max(floor(my - yb), 0), y1 = floor(my + yb),
        z0 = floor(mz - r), z1 = floor(mz + r),
        x = floor(mx - r), y = max(floor(my - yb), 0), z = floor(mz - r),
        found = {},
    }
end

function BedESP.stepScan(self)
    local scan = self.scan
    if not scan then
        return
    end
    local budget = self.settings.cellsPerFrame
    local get = World.get
    local x, y, z = scan.x, scan.y, scan.z
    while budget > 0 do
        local id = get(World, x, y, z)
        if id and BED_HEADS[id] then
            scan.found[bedKey(x, y, z)] = { x = x, y = y, z = z, id = id }
        end
        budget = budget - 1
        x = x + 1
        if x > scan.x1 then
            x = scan.x0
            z = z + 1
            if z > scan.z1 then
                z = scan.z0
                y = y + 1
                if y > scan.y1 then
                    self.beds = scan.found
                    self.scan = nil
                    self.lastScan = os.clock()
                    hudDirty = true
                    return
                end
            end
        end
    end
    scan.x, scan.y, scan.z = x, y, z
end

function BedESP.fromMap(self)
    local found, any = {}, false
    for _, base in pairs(Map.bases or {}) do
        for _, cell in ipairs({ base.bedHead, base.bedFoot }) do
            if type(cell) == "table" then
                local x, y, z = cell.x or cell[1], cell.y or cell[2], cell.z or cell[3]
                if type(x) == "number" then
                    any = true
                    x, y, z = floor(x), floor(y), floor(z)
                    local id = World:get(x, y, z)
                    if BED_HEADS[id] then
                        found[bedKey(x, y, z)] = { x = x, y = y, z = z, id = id }
                    end
                end
            end
        end
    end
    return any and found or nil
end

BedESP.EDGES = {
    { 1, 2 }, { 2, 3 }, { 3, 4 }, { 4, 1 },
    { 5, 6 }, { 6, 7 }, { 7, 8 }, { 8, 5 },
    { 1, 5 }, { 2, 6 }, { 3, 7 }, { 4, 8 },
}

function BedESP.onRender(self)
    if self.scan then
        self:stepScan()
    elseif os.clock() - self.lastScan >= 1 then
        local found = self:fromMap()
        if found then
            self.beds = found
            self.lastScan = os.clock()
        elseif os.clock() - self.lastScan >= self.settings.rescanSeconds then
            self:startScan()
        end
    end

    local mx, my, mz = localPos()
    local mine = myTeam()

    for key, bed in pairs(self.beds) do
        local id = World:get(bed.x, bed.y, bed.z)
        if not BED_HEADS[id] then
            self.beds[key] = nil
        else
            local dir = BED_HEADS[id]
            local fx, fz = bed.x, bed.z
            if dir == "n" then fz = bed.z + 1
            elseif dir == "s" then fz = bed.z - 1
            elseif dir == "e" then fx = bed.x - 1
            elseif dir == "w" then fx = bed.x + 1 end

            local x0 = min(bed.x, fx)
            local x1 = max(bed.x, fx) + 1
            local z0 = min(bed.z, fz)
            local z1 = max(bed.z, fz) + 1
            local y0 = bed.y
            local y1 = bed.y + 0.6

            local owner = bed.owner
            if owner == nil then
                owner = 0
                local ok, res = pcall(Map.bedOwner, bed.x, bed.y, bed.z)
                if ok and type(res) == "number" then
                    owner = res
                    bed.owner = res
                end
            end
            if owner ~= 0 and owner == mine and self.settings.teamCheck then
                continue
            end
            local colour = (self.settings.teamColors and owner ~= 0) and teamColor(owner) or self.settings.bed
            if owner ~= 0 and owner == mine then
                colour = Color3.fromRGB(110, 230, 140)
            end

            local pts = {
                { x0, y0, z0 }, { x1, y0, z0 }, { x1, y0, z1 }, { x0, y0, z1 },
                { x0, y1, z0 }, { x1, y1, z0 }, { x1, y1, z1 }, { x0, y1, z1 },
            }
            local screen = {}
            local visible = true
            for i, p in ipairs(pts) do
                local sx, sy, sz = toScreen(p[1], p[2], p[3])
                if sz <= 0 then
                    visible = false
                    break
                end
                screen[i] = Vector2.new(sx, sy)
            end

            if visible then
                for _, e in ipairs(BedESP.EDGES) do
                    local line = bedLinePool:get()
                    line.From = screen[e[1]]
                    line.To = screen[e[2]]
                    line.Color = colour
                end
                if self.settings.text then
                    local label = bedTextPool:get()
                    local d = floor(dist3(mx, my, mz, bed.x + 0.5, bed.y, bed.z + 0.5))
                    label.Text = (owner ~= 0 and (teamLetter(owner) .. " bed") or "bed") .. "  " .. d .. "m"
                    label.Position = screen[5] - Vector2.new(0, 16)
                    label.Color = colour
                end
            end
        end
    end

    bedLinePool:finish()
    bedTextPool:finish()
end

function BedESP.onDisable(self)
    self.beds = {}
    self.scan = nil
end

---------------------------------------------------------------------------
-- module : Chams
---------------------------------------------------------------------------

local Chams = register({
    name = "Chams",
    category = "Visual",
    key = Enum.KeyCode.C,
    settings = {
        throughWalls = true,
        fill = 0.55,
        outline = 0,
        teamCheck = true,
        range = 150,
        teamColors = true,
        enemy = Color3.fromRGB(240, 90, 110),
        friend = Color3.fromRGB(110, 230, 140),
        target = Color3.fromRGB(255, 215, 90),
    },
    marks = {},
    tag = function(self)
        return self.settings.throughWalls and "xray" or "solid"
    end,
})

local chamsHolder = Instance.new("Folder")
chamsHolder.Name = "isreal_chams"
chamsHolder.Parent = gui

function Chams.markFor(self, id)
    local mark = self.marks[id]
    if mark and mark.Parent then
        return mark
    end
    mark = Instance.new("Highlight")
    mark.Name = "c" .. tostring(id)
    mark.DepthMode = self.settings.throughWalls and Enum.HighlightDepthMode.AlwaysOnTop
        or Enum.HighlightDepthMode.Occluded
    mark.Parent = chamsHolder
    self.marks[id] = mark
    return mark
end

function Chams.onRender(self)
    local s = self.settings
    local mine = myTeam()
    local mx, my, mz = localPos()
    local seen = {}

    for _, rec in ipairs(Others.list()) do
        local model = rec.body and rec.body.model
        local player = rec.player
        local theirTeam = player and (player:GetAttribute("Team") or 0) or 0
        local friendly = mine ~= 0 and theirTeam == mine
        local show = model
            and model.Parent
            and not rec.dead
            and not (s.teamCheck and friendly)
            and (player == nil or player:GetAttribute("Spectator") ~= true)
            and dist3(mx, my, mz, rec.x, rec.y, rec.z) <= s.range

        if show then
            local mark = self:markFor(rec.id)
            seen[rec.id] = true
            if mark.Adornee ~= model then
                mark.Adornee = model
            end
            local colour = (s.teamColors and theirTeam ~= 0) and teamColor(theirTeam)
                or (friendly and s.friend or s.enemy)
            if rec.id == killauraTargetId then
                colour = s.target
            end
            mark.FillColor = colour
            mark.OutlineColor = colour
            mark.FillTransparency = s.fill
            mark.OutlineTransparency = s.outline
            local depth = s.throughWalls and Enum.HighlightDepthMode.AlwaysOnTop
                or Enum.HighlightDepthMode.Occluded
            if mark.DepthMode ~= depth then
                mark.DepthMode = depth
            end
            mark.Enabled = true
        end
    end

    for id, mark in pairs(self.marks) do
        if not seen[id] then
            mark:Destroy()
            self.marks[id] = nil
        end
    end
end

function Chams.onDisable(self)
    for id, mark in pairs(self.marks) do
        mark:Destroy()
        self.marks[id] = nil
    end
end

do
    local Glow = register({
        name = "GlowESP",
        category = "Visual",
        settings = {
            color = Color3.fromRGB(47, 140, 255),
            target = Color3.fromRGB(255, 215, 90),
            teamColors = false,
            teamCheck = true,
            mode = "Image",
            radius = 0.55,
            layers = 6,
            thickness = 0.25,
            size = 1,
            opacity = 0.85,
            fill = "Body",
            range = 150,
            maxPlayers = 8,
        },
        recs = {},
        count = 0,
        tag = function(self)
            return tostring(self.count or 0)
        end,
    })
    Glow.choices = { fill = { "Body", "Dark", "Glow" }, mode = { "Image", "Halo", "Soft", "Shell" } }
    Glow.MAX_LAYERS = 16
    Glow.SHELL_LAYERS = 8
    Glow.HALO_DIRS = 8
    Glow.HALO_RINGS = { { 1.6, 0.5 }, { 3.4, 0.26 } }
    Glow.CUBE_RATIO = 1.3

    function Glow.image(self)
        if self.asset ~= nil then
            return self.asset
        end
        self.asset = false
        if getcustomasset and isfile and isfile("isreal/glowblob.png") then
            local ok, id = pcall(getcustomasset, "isreal/glowblob.png")
            if ok and type(id) == "string" then
                self.asset = id
            end
        end
        return self.asset
    end

    function Glow.visualClone(self, sp, parent, dark)
        local was = sp.Archivable
        sp.Archivable = true
        local ok, p = pcall(sp.Clone, sp)
        sp.Archivable = was
        if not ok or not p then
            return nil
        end
        for _, d in ipairs(p:GetDescendants()) do
            if d:IsA("BasePart") or d:IsA("JointInstance") or d:IsA("Constraint") or d:IsA("LuaSourceContainer") or d:IsA("Attachment") then
                d:Destroy()
            elseif dark and (d:IsA("Decal") or d:IsA("Texture")) then
                d:Destroy()
            end
        end
        p.Anchored = true
        p.CanCollide = false
        p.CanQuery = false
        p.CanTouch = false
        p.CastShadow = false
        if dark then
            p.Color = Color3.new(0, 0, 0)
        end
        p.Parent = parent
        return p
    end

    function Glow.ensure(self)
        if self.root and self.root.Parent then
            return true
        end
        local root = Instance.new("ScreenGui")
        root.Name = "isreal_glow"
        root.IgnoreGuiInset = true
        root.ResetOnSpawn = false
        root.DisplayOrder = 1
        root.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        local cam = Instance.new("Camera")
        cam.Parent = root
        self.cam = cam
        self.vfs = {}
        for i = 1, self.MAX_LAYERS + 1 do
            local vf = Instance.new("ViewportFrame")
            vf.Size = UDim2.fromScale(1, 1)
            vf.BackgroundTransparency = 1
            vf.CurrentCamera = cam
            vf.ZIndex = i <= self.MAX_LAYERS and (self.MAX_LAYERS + 1 - i) or 20
            local wm = Instance.new("WorldModel")
            wm.Parent = vf
            vf.Parent = root
            self.vfs[i] = { vf = vf, wm = wm }
        end
        local group = Instance.new("CanvasGroup")
        group.Name = "images"
        group.Size = UDim2.fromScale(1, 1)
        group.BackgroundTransparency = 1
        group.ZIndex = 10
        group.Parent = root
        self.imageGroup = group
        local ok = pcall(function()
            root.Parent = gui.Parent
        end)
        if not ok then
            root:Destroy()
            return false
        end
        self.root = root
        return true
    end

    function Glow.drop(self, id)
        local e = self.recs[id]
        if not e then
            return
        end
        for _, list in pairs(e.clones) do
            for _, p in ipairs(list) do
                p:Destroy()
            end
        end
        for _, img in ipairs(e.imgs or {}) do
            img:Destroy()
        end
        self.recs[id] = nil
    end

    function Glow.shape(self)
        local s = self.settings
        local layers = clamp(floor(s.layers), 1, self.SHELL_LAYERS)
        if s.mode == "Image" then
            return 0, 0
        elseif s.mode == "Halo" then
            return self.HALO_DIRS * #self.HALO_RINGS, 0
        elseif s.mode == "Shell" then
            return layers, clamp(s.thickness, 0.02, 1)
        end
        return layers, clamp(s.radius, 0.05, 2) / layers
    end

    local function shellPart(size, cf, parent)
        local p = Instance.new("Part")
        p.Anchored = true
        p.CanCollide = false
        p.CanQuery = false
        p.CanTouch = false
        p.CastShadow = false
        p.Material = Enum.Material.SmoothPlastic
        p.Color = Color3.new(1, 1, 1)
        p.Size = size
        p.CFrame = cf
        p.Parent = parent
        return p
    end

    function Glow.build(self, id, model)
        self:drop(id)
        local s = self.settings
        local src, limbs = {}, {}
        for _, d in ipairs(model:GetDescendants()) do
            if d:IsA("BasePart") then
                src[#src + 1] = d
                local z = d.Size
                if d.Transparency < 0.5 and math.min(z.X, z.Y, z.Z) >= 0.45 then
                    limbs[#limbs + 1] = d
                end
            end
        end
        local layers, step = self:shape()
        local shellSrc = s.mode == "Shell" and src or limbs
        local e = {
            model = model, src = src, shellSrc = shellSrc, clones = {}, n = #src,
            cfs = table.create(#src), scfs = table.create(#shellSrc),
            layers = layers, step = step, fill = s.fill, mode = s.mode, checkAt = os.clock() + 0.5,
        }
        if s.mode == "Image" then
            e.imgs = {}
            for i = 1, #limbs do
                local img = Instance.new("ImageLabel")
                img.BackgroundTransparency = 1
                img.Image = self:image() or ""
                img.ScaleType = Enum.ScaleType.Slice
                img.SliceCenter = Rect.new(64, 64, 96, 96)
                img.AnchorPoint = Vector2.new(0.5, 0.5)
                img.ZIndex = 10
                img.Visible = false
                img.Parent = self.imageGroup or self.root
                e.imgs[i] = img
            end
        end
        for L = 1, layers do
            local list = {}
            local grow = Vector3.one * (2 * step * L)
            for i, sp in ipairs(shellSrc) do
                list[i] = shellPart(sp.Size + grow, sp.CFrame, self.vfs[L].wm)
            end
            e.clones[L] = list
        end
        if s.fill ~= "Glow" then
            local list = {}
            local wm = self.vfs[self.MAX_LAYERS + 1].wm
            for i, sp in ipairs(src) do
                local p = self:visualClone(sp, wm, s.fill == "Dark")
                if not p then
                    p = shellPart(sp.Size, sp.CFrame, wm)
                    p.Color = s.fill == "Dark" and Color3.new(0, 0, 0) or sp.Color
                    p.Transparency = sp.Transparency
                end
                list[i] = p
            end
            e.clones.body = list
        end
        self.recs[id] = e
        return e
    end

    function Glow.stale(self, e, model, now)
        local s = self.settings
        local layers, step = self:shape()
        if e.model ~= model or e.layers ~= layers or e.step ~= step or e.fill ~= s.fill or e.mode ~= s.mode then
            return true
        end
        if now >= e.checkAt then
            e.checkAt = now + 0.5
            local n = 0
            for _, d in ipairs(model:GetDescendants()) do
                if d:IsA("BasePart") then
                    n = n + 1
                end
            end
            if n ~= e.n then
                return true
            end
            for _, sp in ipairs(e.shellSrc) do
                if sp.Transparency >= 0.5 then
                    return true
                end
            end
        end
        for _, sp in ipairs(e.src) do
            if not sp.Parent then
                return true
            end
        end
        return false
    end

    function Glow.placeImages(self, e, colour, op)
        local k = clamp(self.settings.size, 0.3, 3)
        local asset = self:image() or ""
        for i, sp in ipairs(e.shellSrc) do
            local img = e.imgs[i]
            if img then
                local cf, z = sp.CFrame, sp.Size * 0.5
                local c = camera:WorldToViewportPoint(cf.Position)
                if c.Z <= 0.1 then
                    img.Visible = false
                else
                    local axes = { cf.RightVector * z.X, cf.UpVector * z.Y, cf.LookVector * z.Z }
                    local long = (z.X >= z.Y and z.X >= z.Z) and 1 or ((z.Y >= z.Z) and 2 or 3)
                    local sv, behind = {}, false
                    for j = 1, 3 do
                        local q = camera:WorldToViewportPoint(cf.Position + axes[j])
                        local q2 = camera:WorldToViewportPoint(cf.Position - axes[j])
                        behind = behind or q.Z <= 0.1 or q2.Z <= 0.1
                        sv[j] = Vector2.new(q.X - q2.X, q.Y - q2.Y) * 0.5
                    end
                    local u = sv[long]
                    local zmax, zmin = math.max(z.X, z.Y, z.Z), math.min(z.X, z.Y, z.Z)
                    if zmax <= zmin * self.CUBE_RATIO or u.Magnitude < 1 then
                        u = Vector2.new(1, 0)
                    else
                        u = u.Unit
                    end
                    local n = Vector2.new(-u.Y, u.X)
                    local eu, en = 0, 0
                    for j = 1, 3 do
                        eu = eu + math.abs(sv[j]:Dot(u))
                        en = en + math.abs(sv[j]:Dot(n))
                    end
                    local vp = camera.ViewportSize
                    local pps = math.max(sv[1].Magnitude / math.max(z.X, 0.05), sv[2].Magnitude / math.max(z.Y, 0.05), sv[3].Magnitude / math.max(z.Z, 0.05))
                    local pad = clamp(pps * 0.3 * k, 2, 40)
                    if behind or eu > vp.X * 1.5 or en > vp.Y * 1.5 then
                        img.Visible = false
                        continue
                    end
                    img.SliceScale = pad / 64
                    img.Size = UDim2.fromOffset(2 * eu + 2 * pad, 2 * en + 2 * pad)
                    img.Position = UDim2.fromOffset(c.X, c.Y)
                    img.Rotation = math.deg(math.atan2(u.Y, u.X))
                    img.ImageColor3 = colour
                    img.ImageTransparency = 0
                    if img.Image == "" then
                        img.Image = asset
                    end
                    img.Visible = true
                end
            end
        end
    end

    function Glow.onRender(self)
        if not self:ensure() then
            return
        end
        local s = self.settings
        local now = os.clock()
        self.cam.CFrame = camera.CFrame
        self.cam.FieldOfView = camera.FieldOfView
        local layers = self:shape()
        local op = clamp(s.opacity, 0.05, 1)
        local soft = s.mode == "Soft"
        local halo = s.mode == "Halo"
        local px = clamp(s.size, 0.3, 3) * math.max(camera.ViewportSize.Y, 360) / 1080
        for L = 1, self.MAX_LAYERS do
            local v = self.vfs[L].vf
            v.Visible = L <= layers
            v.LightColor = Color3.new(0, 0, 0)
            v.Ambient = Color3.new(1, 1, 1)
            local a
            if halo and L <= layers then
                local ring = self.HALO_RINGS[floor((L - 1) / self.HALO_DIRS) + 1]
                local ang = ((L - 1) % self.HALO_DIRS) * (2 * math.pi / self.HALO_DIRS)
                local r = math.max(1, ring[1] * px)
                v.Position = UDim2.fromOffset(math.floor(math.cos(ang) * r + 0.5), math.floor(math.sin(ang) * r + 0.5))
                a = op * ring[2]
            else
                v.Position = UDim2.fromOffset(0, 0)
                a = soft and op * 0.34 * (1 - (L - 1) / layers) or op * (0.55 ^ (L - 1))
            end
            v.ImageTransparency = 1 - a
        end
        if self.imageGroup then
            self.imageGroup.Visible = s.mode == "Image"
            self.imageGroup.GroupTransparency = 1 - op
        end
        local body = self.vfs[self.MAX_LAYERS + 1].vf
        body.Visible = s.fill ~= "Glow"
        local lighting = game:GetService("Lighting")
        local dark = s.fill == "Dark"
        local okSun, sun = pcall(lighting.GetSunDirection, lighting)
        body.Ambient = dark and Color3.new(0, 0, 0) or lighting.Ambient
        body.LightColor = (dark or lighting.Brightness <= 0) and Color3.new(0, 0, 0) or Color3.new(1, 1, 1):Lerp(Color3.new(0, 0, 0), 1 - math.min(lighting.Brightness / 3, 1))
        body.LightDirection = okSun and -sun or camera.CFrame.LookVector
        local mine = myTeam()
        local mx, my, mz = localPos()
        local pick = {}
        for _, rec in ipairs(Others.list()) do
            local model = rec.body and rec.body.model
            local player = rec.player
            local team = player and (player:GetAttribute("Team") or 0) or 0
            local friendly = mine ~= 0 and team == mine
            if model and model.Parent and player and not rec.dead
                and not (s.teamCheck and friendly)
                and player:GetAttribute("Spectator") ~= true then
                local d = dist3(mx, my, mz, rec.x, rec.y, rec.z)
                if d <= s.range then
                    pick[#pick + 1] = { rec = rec, d = d, team = team, model = model }
                end
            end
        end
        table.sort(pick, function(a, b)
            return a.d < b.d
        end)
        local seen = {}
        local bodyWm = self.vfs[self.MAX_LAYERS + 1].wm
        for i = 1, math.min(#pick, clamp(floor(s.maxPlayers), 1, 20)) do
            local it = pick[i]
            local rec = it.rec
            local e = self.recs[rec.id]
            if not e or self:stale(e, it.model, now) then
                e = self:build(rec.id, it.model)
            end
            seen[rec.id] = true
            local colour = (s.teamColors and it.team ~= 0) and teamColor(it.team) or s.color
            if rec.id == killauraTargetId then
                colour = s.target
            end
            if e.colour ~= colour then
                e.colour = colour
                for key, list in pairs(e.clones) do
                    if key ~= "body" then
                        for _, p in ipairs(list) do
                            p.Color = colour
                        end
                    end
                end
            end
            if e.imgs then
                self:placeImages(e, colour, op)
            end
            local scfs = e.scfs
            for k, sp in ipairs(e.shellSrc) do
                scfs[k] = sp.CFrame
            end
            for L = 1, e.layers do
                local wm = self.vfs[L].wm
                pcall(wm.BulkMoveTo, wm, e.clones[L], scfs, Enum.BulkMoveMode.FireCFrameChanged)
            end
            if e.clones.body then
                local cfs = e.cfs
                for k, sp in ipairs(e.src) do
                    cfs[k] = sp.CFrame
                end
                pcall(bodyWm.BulkMoveTo, bodyWm, e.clones.body, cfs, Enum.BulkMoveMode.FireCFrameChanged)
            end
        end
        for id in pairs(self.recs) do
            if not seen[id] then
                self:drop(id)
            end
        end
        self.count = #pick
    end

    function Glow.onDisable(self)
        for id in pairs(self.recs) do
            self:drop(id)
        end
        if self.root then
            self.root:Destroy()
            self.root = nil
        end
    end
end

---------------------------------------------------------------------------
-- module : KillAura
---------------------------------------------------------------------------

local View = { owners = {} }

function View.claim(owner, mode)
    View.owners[owner] = mode or 1
    Controller.viewOverride = mode or 1
end

function View.release(owner)
    View.owners[owner] = nil
    for _, mode in pairs(View.owners) do
        Controller.viewOverride = mode
        return
    end
    Controller.viewOverride = nil
end

local KillAura = register({
    name = "KillAura",
    category = "Combat",
    key = Enum.KeyCode.R,
    settings = {
        reach = 4.2,
        delayTicks = 2,
        aimLeadTicks = 1,
        thirdPerson = true,
        viewHold = 0.4,
        swingSpeed = 2,
        onlyInGame = true,
        ring = true,
        rotate = true,
        teammates = false,
        wallCheck = true,
        targets = 1,
        mode = 2,
        switchTicks = 6,
        waitResist = true,
        resistTicks = 10,
        pingComp = 1,
        swingWait = true,
        crits = false,
        critWait = 14,
        critFall = 2,
        skipImmune = true,
        immuneMisses = 3,
        immuneSecs = 2,
        freshSecs = 6,
        hitSound = "",
        hitVolume = 1,
        ringColor = Color3.fromRGB(225, 18, 18),
        flashColor = Color3.fromRGB(255, 110, 110),
    },
    cooldown = 0,
    hpSeen = {},
    fullHitAt = {},
    switchIndex = 1,
    switchTimer = 0,
    target = nil,
    aimedId = nil,
    aimTicks = 0,
    checks = {},
    hits = 0,
    misses = 0,
    missRun = setmetatable({}, { __mode = "k" }),
    immuneUntil = setmetatable({}, { __mode = "k" }),
    deadSeen = setmetatable({}, { __mode = "k" }),
    spawnedAt = setmetatable({}, { __mode = "k" }),
    graceLog = {},
    immuneSkips = 0,
    tag = function(self)
        return self.settings.mode == 2 and "Switch" or "Single"
    end,
})

local function hitboxPoint(rec, ex, ey, ez, inset)
    local hw = Physics.HALF_W - inset
    local px = clamp(ex, rec.x - hw, rec.x + hw)
    local py = clamp(ey, rec.y + inset, rec.y + Physics.HEIGHT - inset)
    local pz = clamp(ez, rec.z - hw, rec.z + hw)
    return px, py, pz
end

local function aimPointOf(rec, ex, ey, ez)
    if ex then
        return hitboxPoint(rec, ex, ey, ez, 0.12)
    end
    return rec.x, rec.y + Physics.EYE * 0.85, rec.z
end

hookState.isBotRec = function(rec)
    local m = hookState.antiBotMod
    if not (m and m.enabled) then
        return false
    end
    if rec.villager or rec.mob then
        return false
    end
    local p = rec.player
    if rec.ghost or p == nil or typeof(p) ~= "Instance" or p.Parent == nil then
        return true
    end
    local team = p:GetAttribute("Team")
    if type(team) ~= "number" or team <= 0 then
        return true
    end
    if p:IsA("Player") then
        return p.Parent ~= Players or rec.id ~= p.UserId
    end
    if m.settings.mode == "All" then
        return true
    end
    local bots = ReplicatedStorage:FindFirstChild("Bots")
    if p.Parent ~= bots or p:GetAttribute("UserId") ~= rec.id then
        return true
    end
    local plan = p:GetAttribute("Plan")
    if type(plan) ~= "string" or plan:lower():find("decoy") then
        return true
    end
    return false
end

local function lineOfSight(ox, oy, oz, tx, ty, tz)
    local dx, dy, dz = tx - ox, ty - oy, tz - oz
    local len = sqrt(dx * dx + dy * dy + dz * dz)
    if len <= 0.0001 then
        return true
    end
    local hx = World:raycast(ox, oy, oz, dx / len, dy / len, dz / len, len)
    return hx == nil
end

function KillAura.watchSpawns(self)
    local now = os.clock()
    for _, rec in ipairs(Others.list()) do
        local p = rec.player
        if p then
            local dead = p:GetAttribute("Dead") == true
            if self.deadSeen[p] == true and not dead then
                self.spawnedAt[p] = now
                self.missRun[p] = 0
                self.immuneUntil[p] = nil
            end
            self.deadSeen[p] = dead
        end
    end
end

function KillAura.immune(self, player)
    if not (player and self.settings.skipImmune) then
        return false
    end
    if player:GetAttribute("Dead") == true then
        return true
    end
    local t = self.immuneUntil[player]
    if t and os.clock() < t then
        self.immuneSkips = self.immuneSkips + 1
        return true
    end
    return false
end

function KillAura.noteResult(self, player, landed)
    if not player then
        return
    end
    local now = os.clock()
    local born = self.spawnedAt[player]
    local fresh = born and now - born < clamp(self.settings.freshSecs, 0, 15)
    if landed then
        self.missRun[player] = 0
        self.immuneUntil[player] = nil
        if fresh then
            local log = self.graceLog
            log[#log + 1] = string.format("%.2f", now - born)
            if #log > 10 then
                table.remove(log, 1)
            end
            self.spawnedAt[player] = nil
        end
        return
    end
    local run = (self.missRun[player] or 0) + 1
    self.missRun[player] = run
    local need = fresh and 1 or max(1, floor(self.settings.immuneMisses))
    if run >= need then
        self.immuneUntil[player] = now + (fresh and 1 or clamp(self.settings.immuneSecs, 0.5, 10))
        self.missRun[player] = 0
    end
end

function KillAura.pick(self)
    local s = self.settings
    local mine = myTeam()
    local ox, oy, oz = localPos()
    -- Controller.eye() is already in block space (state.y + Physics.EYE), not studs.
    local eye = Controller.eye()
    local ex, ey, ez = eye.X, eye.Y, eye.Z

    local best, bestD = nil, huge
    local pool = {}
    local reachMax = hookState.combatReachRange and hookState.combatReachRange(s.reach) or s.reach
    for _, rec in ipairs(Others.list()) do
        local player = rec.player
        local theirTeam = player and (player:GetAttribute("Team") or 0) or 0
        local friendly = mine ~= 0 and theirTeam == mine
        local skip = rec.dead
            or rec.villager
            or (player and player:GetAttribute("Spectator") == true)
            or (friendly and not s.teammates)
            or hookState.isBotRec(rec)
            or self:immune(player)
        if not skip then
            local hx, hy, hz = hitboxPoint(rec, ex, ey, ez, 0)
            local d = dist3(ex, ey, ez, hx, hy, hz)
            if d <= reachMax and d < bestD then
                local ax, ay, az = aimPointOf(rec, ex, ey, ez)
                if (not s.wallCheck) or lineOfSight(ex, ey, ez, ax, ay, az) then
                    best, bestD = rec, d
                end
            end
            if d <= reachMax and s.mode == 2 then
                local ax, ay, az = aimPointOf(rec, ex, ey, ez)
                if (not s.wallCheck) or lineOfSight(ex, ey, ez, ax, ay, az) then
                    pool[#pool + 1] = rec
                end
            end
        end
    end
    if s.mode ~= 2 or #pool <= 1 then
        self.switchTimer = 0
        return best
    end
    table.sort(pool, function(a, b)
        return a.id < b.id
    end)
    self.switchTimer = self.switchTimer + 1
    if self.switchTimer >= max(s.switchTicks, 1) then
        self.switchTimer = 0
        self.switchIndex = self.switchIndex + 1
    end
    if self.switchIndex > #pool then
        self.switchIndex = 1
    end
    return pool[self.switchIndex]
end

if makefolder and isfolder then
    pcall(function()
        if not isfolder("brutality") then
            makefolder("brutality")
        end
        if not isfolder("brutality/sounds") then
            makefolder("brutality/sounds")
        end
    end)
end

function KillAura.hitAsset(self)
    local name = self.settings.hitSound
    if type(name) ~= "string" or name == "" or not (isfile and getcustomasset) then
        return nil
    end
    if self.soundName == name then
        return self.soundId
    end
    self.soundName, self.soundId = name, nil
    name = name:gsub("/", ""):gsub(string.char(92), "")
    local exts = name:match("%.%w+$") and { "" } or { ".ogg", ".mp3", ".wav" }
    for _, ext in ipairs(exts) do
        local path = "brutality/sounds/" .. name .. ext
        if isfile(path) then
            local ok, id = pcall(getcustomasset, path)
            if ok and type(id) == "string" then
                self.soundId = id
            end
            break
        end
    end
    return self.soundId
end

function KillAura.playHit(self)
    local id = self:hitAsset()
    if not id then
        return
    end
    local snd = Instance.new("Sound")
    snd.SoundId = id
    snd.Volume = clamp(self.settings.hitVolume, 0, 3)
    snd.Parent = game:GetService("SoundService")
    snd:Play()
    game:GetService("Debris"):AddItem(snd, 6)
end

function KillAura.critHold(self)
    self.wantJump = false
    if not self.settings.crits then
        return false
    end
    local st = Controller.state()
    local fly = Modules.Fly
    local sc = Modules.Scaffold
    if (fly and fly.enabled) or (sc and sc.enabled and sc.active) or st.climbable or st.inWater or st.inLava then
        self.critWaited = 0
        return false
    end
    if not st.onGround and (st.my or 0) < 0 then
        self.fallTicks = (self.fallTicks or 0) + 1
        if self.fallTicks >= clamp(floor(self.settings.critFall), 1, 6) then
            self.critWaited = 0
            self.critTries = (self.critTries or 0) + 1
            return false
        end
        return true
    end
    self.fallTicks = 0
    self.critWaited = (self.critWaited or 0) + 1
    if self.critWaited > clamp(self.settings.critWait, 0, 40) then
        self.critWaited = 0
        return false
    end
    if st.onGround then
        self.wantJump = true
    end
    return true
end

function KillAura.critInput(self, input)
    if self.wantJump and not input.sneak and Controller.state().onGround then
        input.jump = true
    end
end

function KillAura.trackResist(self)
    local now = os.clock()
    local window = self.settings.resistTicks / TPS
    local okP, list = pcall(Players.GetPlayers, Players)
    for _, p in ipairs(okP and type(list) == "table" and list or {}) do
        local hp = p:GetAttribute("Health")
        local last = self.hpSeen[p]
        if type(hp) == "number" then
            if last and hp < last and now - (self.fullHitAt[p] or -10) >= window then
                self.fullHitAt[p] = now
            end
            self.hpSeen[p] = hp
        end
    end
    for p in pairs(self.hpSeen) do
        if not p.Parent then
            self.hpSeen[p] = nil
            self.fullHitAt[p] = nil
        end
    end
end

function KillAura.resisting(self, victim)
    if not (self.settings.waitResist and victim) then
        return false
    end
    local at = self.fullHitAt[victim]
    if at == nil then
        return false
    end
    local okP, ping = pcall(LocalPlayer.GetNetworkPing, LocalPlayer)
    ping = okP and type(ping) == "number" and clamp(ping, 0, 0.3) or 0
    local window = max(0, self.settings.resistTicks / TPS - clamp(self.settings.pingComp, 0, 3) * ping)
    return os.clock() - at < window
end

function KillAura.onTick(self)
    if UIState.any() or LocalPlayer:GetAttribute("Dead") == true then
        self.target = nil
        killauraTargetId = nil
        return
    end

    for i = #self.checks, 1, -1 do
        local c = self.checks[i]
        c.ticks = c.ticks - 1
        local hp = c.player.Parent and (c.player:GetAttribute("Health") or 0) or c.hp
        if hp < c.hp or c.player:GetAttribute("Dead") == true then
            self:noteResult(c.player, true)
            self.hits = self.hits + 1
            self.lastHitAt = os.clock()
            self:playHit()
            table.remove(self.checks, i)
            hudDirty = true
        elseif c.ticks <= 0 then
            self:noteResult(c.player, false)
            self.misses = self.misses + 1
            table.remove(self.checks, i)
            hudDirty = true
        end
    end

    self:trackResist()
    self:watchSpawns()

    local target = nil
    if not self.settings.onlyInGame or inGame() then
        target = self:pick()
    end
    self.target = target
    killauraTargetId = target and target.id or nil

    if self.cooldown > 0 then
        self.cooldown = self.cooldown - 1
    end
    if not target then
        self.aimedId = nil
        self.aimTicks = 0
        return
    end

    if self.settings.rotate then
        local eye = Controller.eye()
        local ex, ey, ez = eye.X, eye.Y, eye.Z
        local cr = hookState.combatReachMod
        if cr and cr.enabled and (cr.offX ~= 0 or cr.offZ ~= 0) then
            local ox, oy, oz = hookState.packetOffset()
            ex, ey, ez = ex + ox, ey + oy, ez + oz
        end
        local ax, ay, az = aimPointOf(target, ex, ey, ez)
        local yaw, pitch = Aim.toward(ex, ey, ez, ax, ay, az)
        Aim.request(yaw, pitch, 2)
        if self.aimedId == target.id then
            self.aimTicks = self.aimTicks + 1
        else
            self.aimedId = target.id
            self.aimTicks = 0
        end
        if self.aimTicks < self.settings.aimLeadTicks then
            return
        end
    end

    if self.cooldown > 0 then
        return
    end
    if self:resisting(target.player) then
        if self.settings.swingWait then
            self.cooldown = max(self.settings.delayTicks, 1)
            Controller.swing()
        end
        return
    end
    if self:critHold() then
        return
    end
    local lag = hookState.fakeLagMod
    if lag and lag.enabled and lag.holding and lag.settings.hitRelease then
        lag.flush = true
        return
    end
    local cr = hookState.combatReachMod
    if cr and cr.enabled and not cr:inServerReach(target, self.settings.reach) then
        cr.waits = cr.waits + 1
        return
    end
    self.cooldown = max(self.settings.delayTicks, 1)

    local victim = target.player
    if victim then
        self.checks[#self.checks + 1] = { player = victim, hp = victim:GetAttribute("Health") or 0, ticks = 12 }
    end
    Remotes.Attack:FireServer(target.id)
    self.lastSwing = { player = victim, at = os.clock() }
    Controller.swing()
    local held = Inv.held()
    local kb = (held and held.ench and held.ench.knockback) or 0
    Controller.onHit((Controller.state().sprinting and 1 or 0) + kb)
end

local ringPool = makePool("ring", "Line", function(d)
    d.Thickness = 2
    d.Transparency = 1
end)

local RING_SEGMENTS = 36
local RING_FADE = 0.4
local RING_FLASH = 0.3

function KillAura.onRender(self)
    if not self.settings.ring then
        ringPool:finish()
        return
    end
    local now = os.clock()
    if self.target then
        self.ringRec = self.target
        self.ringSeen = now
    end
    local rec = self.ringRec
    local since = now - (self.ringSeen or -10)
    if not rec or since > RING_FADE then
        ringPool:finish()
        return
    end
    local fade = self.target and 1 or clamp(1 - since / RING_FADE, 0, 1)
    local flash = clamp(1 - (now - (self.lastHitAt or -10)) / RING_FLASH, 0, 1)
    local wave = now * 3
    local phase = (math.sin(wave) + 1) * 0.5
    local dir = math.cos(wave) >= 0 and -1 or 1
    local radius = 0.62 + flash * 0.3
    local color = self.settings.ringColor:Lerp(self.settings.flashColor, flash)
    local rx, ry, rz = drawnPos(rec)
    for layer = 0, 2 do
        local h = ry + 0.05 + phase * (Physics.HEIGHT - 0.1) + dir * layer * 0.09
        local alpha = fade * (layer == 0 and 1 or (layer == 1 and 0.5 or 0.22))
        local px, py, pz, pon
        for i = 0, RING_SEGMENTS do
            local a = i / RING_SEGMENTS * math.pi * 2
            local sx, sy, sz = toScreen(rx + math.cos(a) * radius, h, rz + math.sin(a) * radius)
            if i > 0 and pz > 0 and sz > 0 then
                local line = ringPool:get()
                line.From = Vector2.new(px, py)
                line.To = Vector2.new(sx, sy)
                line.Color = color
                line.Transparency = alpha
                line.Thickness = layer == 0 and (2 + flash * 2) or 1.5
            end
            px, py, pz = sx, sy, sz
        end
    end
    ringPool:finish()
end

function KillAura.viewTick(self)
    local anim = Modules.Animations
    local keepFirst = anim and anim.enabled and anim.settings.firstPersonWithAura
    local now = os.clock()
    if self.target then
        self.viewSeen = now
    end
    local want = self.enabled and self.settings.thirdPerson and not keepFirst
        and self.viewSeen and now - self.viewSeen < clamp(self.settings.viewHold or 0.4, 0, 3)
    if want and not self.viewHeld then
        View.claim("KillAura", 1)
        self.viewHeld = true
    elseif not want and self.viewHeld then
        View.release("KillAura")
        self.viewHeld = false
    end
end

function KillAura.swingTick(self)
    local sp = clamp(floor(self.settings.swingSpeed or 1), 1, 3)
    if sp <= 1 then
        return
    end
    local ok, a = pcall(Controller.anim)
    if ok and a and a.swinging and (a.swingInt or -1) >= 0 then
        a.swingInt = min(a.swingInt + sp - 1, 5)
    end
end

KillAura.tickCore = KillAura.onTick
KillAura.onTick = function(self)
    self:tickCore()
    self:viewTick()
    self:swingTick()
end

function KillAura.onEnable(self)
    self.hits, self.misses, self.checks = 0, 0, {}
    self.viewSeen, self.viewHeld = nil, false
end

function KillAura.onDisable(self)
    View.release("KillAura")
    self.viewSeen, self.viewHeld = nil, false
    self.ringRec = nil
    ringPool:finish()
    self.target = nil
    self.cooldown = 0
    self.aimedId = nil
    self.aimTicks = 0
    killauraTargetId = nil
end

---------------------------------------------------------------------------
-- module : WallESP + KillAura target hud
---------------------------------------------------------------------------

do
    local stale = gui.Parent and gui.Parent:FindFirstChild("isreal_wallesp")
    if stale then
        stale:Destroy()
    end
    if not hookState.heldOf then
        hookState.heldOf = setmetatable({}, { __mode = "k" })
    end
    if not hookState.heldHooked then
        local inner = Body.draw
        Body.draw = function(body, a, b, c, d, e, f, g, h, i, held, ...)
            local t = hookState.heldOf
            if t then
                t[body] = held or false
            end
            return inner(body, a, b, c, d, e, f, g, h, i, held, ...)
        end
        hookState.heldHooked = true
    end

    local function heldKeyOf(rec)
        local body = rec and rec.body
        local t = hookState.heldOf
        local k = body and t and t[body]
        if type(k) == "string" then
            return k
        end
        return nil
    end

    local function itemLabel(key)
        if not key then
            return nil
        end
        if string.sub(key, 1, 4) == "bow_" then
            return "Bow"
        end
        return (key:gsub("_", " "):gsub("(%a)(%w*)", function(a, b)
            return string.upper(a) .. b
        end))
    end

    local iconKey = setmetatable({}, { __mode = "k" })
    local iconHas = setmetatable({}, { __mode = "k" })
    local function setIcon(img, key)
        key = key or ""
        if iconKey[img] == key then
            return iconHas[img] == true
        end
        iconKey[img] = key
        local ok, has = pcall(artIcon, img, key ~= "" and key or nil)
        iconHas[img] = ok and has == true
        return iconHas[img]
    end

    local MATS = { "leather", "chain", "iron", "diamond" }
    local TOOLS = { "wood", "stone", "iron", "diamond" }

    local function gearOf(rec)
        local list = {}
        local player = rec.player
        if player then
            local tier = player:GetAttribute("ArmorTier")
            local mat = type(tier) == "number" and MATS[tier]
            if mat then
                list[#list + 1] = "leather_helmet"
                list[#list + 1] = "leather_chestplate"
                list[#list + 1] = mat .. "_leggings"
                list[#list + 1] = mat .. "_boots"
            end
            local pick = player:GetAttribute("PickTier")
            if type(pick) == "number" and TOOLS[pick] then
                list[#list + 1] = TOOLS[pick] .. "_pickaxe"
            end
            local axe = player:GetAttribute("AxeTier")
            if type(axe) == "number" and TOOLS[axe] then
                list[#list + 1] = TOOLS[axe] .. "_axe"
            end
            if player:GetAttribute("Shears") == true then
                list[#list + 1] = "shears"
            end
        end
        return heldKeyOf(rec), list
    end

    local GEAR_SLOTS = 8

    local Mirror = {}
    Mirror.__index = Mirror
    hookState.Mirror = Mirror

    function Mirror.new(model, parent, body, opts)
        local self = setmetatable({ model = model, parent = parent, body = body, opts = opts or {}, dirty = true, built = 0 }, Mirror)
        self.conns = {
            model.DescendantAdded:Connect(function()
                self.dirty = true
            end),
            model.DescendantRemoving:Connect(function()
                self.dirty = true
            end),
        }
        return self
    end

    function Mirror.rebuild(self)
        if self.copy then
            self.copy:Destroy()
            self.copy, self.src, self.dst = nil, nil, nil
        end
        self.dirty = false
        self.built = os.clock()
        local model = self.model
        if not model.Parent then
            return
        end
        local was = model.Archivable
        model.Archivable = true
        local ok, copy = pcall(model.Clone, model)
        model.Archivable = was
        if not ok or not copy then
            return
        end
        local opts = self.opts
        local srcAll, dstAll = {}, {}
        for _, d in ipairs(model:GetDescendants()) do
            if d:IsA("BasePart") then
                srcAll[#srcAll + 1] = d
            end
        end
        for _, d in ipairs(copy:GetDescendants()) do
            if d:IsA("BasePart") then
                dstAll[#dstAll + 1] = d
            elseif d:IsA("LuaSourceContainer") then
                d:Destroy()
            elseif opts.noTextures and (d:IsA("Texture") or d:IsA("Decal")) then
                d:Destroy()
            end
        end
        if #srcAll ~= #dstAll then
            copy:Destroy()
            self.dirty = true
            return
        end
        local skip = {}
        local item = opts.noItem and self.body and self.body.item
        if item and type(item.parts) == "table" then
            for _, part in ipairs(item.parts) do
                skip[part] = true
            end
        end
        local src, dst = {}, {}
        for i = 1, #srcAll do
            local a = srcAll[i]
            if skip[a] or (opts.keep and not opts.keep(a)) or a.Transparency >= 1 and not a:FindFirstChildWhichIsA("Texture") then
                dstAll[i]:Destroy()
            else
                src[#src + 1] = a
                dst[#dst + 1] = dstAll[i]
            end
        end
        if opts.tint then
            for _, part in ipairs(dst) do
                part.Color = opts.tint
                part.Material = Enum.Material.SmoothPlastic
            end
        end
        copy.Parent = self.parent
        self.copy, self.src, self.dst = copy, src, dst
        self.sig = self:signature()
    end

    function Mirror.signature(self)
        local skip = {}
        local item = self.opts.noItem and self.body and self.body.item
        if item and type(item.parts) == "table" then
            for _, part in ipairs(item.parts) do
                skip[part] = true
            end
        end
        local parts, tex = 0, 0
        for _, d in ipairs(self.model:GetDescendants()) do
            if d:IsA("BasePart") then
                if not skip[d] then
                    parts = parts + 1
                end
            elseif (d:IsA("Texture") or d:IsA("Decal")) and not skip[d.Parent] then
                tex = tex + 1
            end
        end
        return parts * 65536 + tex
    end

    function Mirror.sync(self)
        if self.dirty and os.clock() - self.built > 0.25 then
            if self.copy and self.sig and self.model.Parent and self:signature() == self.sig then
                self.dirty = false
                self.built = os.clock()
                self.skipped = (self.skipped or 0) + 1
            else
                self:rebuild()
            end
        end
        local src, dst = self.src, self.dst
        if not src then
            return false
        end
        local last = self.last
        if not last or self.lastSrc ~= src then
            last = {}
            self.last, self.lastSrc = last, src
            self.tTick = 0
        end
        self.tTick = ((self.tTick or 0) + 1) % 6
        local checkT = self.tTick == 1
        local parts, frames, n = self.moveParts or {}, self.moveFrames or {}, 0
        self.moveParts, self.moveFrames = parts, frames
        for i = 1, #src do
            local a = src[i]
            local cf = a.CFrame
            if last[i] ~= cf then
                last[i] = cf
                n = n + 1
                parts[n] = dst[i]
                frames[n] = cf
            end
            if checkT then
                local t = a.Transparency
                local b = dst[i]
                if b.Transparency ~= t then
                    b.Transparency = t
                end
            end
        end
        if n > 0 then
            for i = #parts, n + 1, -1 do
                parts[i], frames[i] = nil, nil
            end
            if not pcall(workspace.BulkMoveTo, workspace, parts, frames, Enum.BulkMoveMode.FireCFrameChanged) then
                for i = 1, n do
                    parts[i].CFrame = frames[i]
                end
            end
        end
        return true
    end

    function Mirror.head(self)
        return self.dst and self.dst[1]
    end

    function Mirror.destroy(self)
        for _, c in ipairs(self.conns) do
            c:Disconnect()
        end
        if self.copy then
            self.copy:Destroy()
        end
        self.copy, self.src, self.dst = nil, nil, nil
    end

    local espGui = Instance.new("ScreenGui")
    espGui.Name = "isreal_wallesp"
    espGui.ResetOnSpawn = false
    espGui.IgnoreGuiInset = true
    espGui.DisplayOrder = 999
    espGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    espGui.Enabled = false
    espGui.Parent = gui.Parent

    local stage = Instance.new("Frame")
    stage.Name = "stage"
    stage.BackgroundTransparency = 1
    stage.BorderSizePixel = 0
    stage.Parent = espGui

    local vf = Instance.new("ViewportFrame")
    vf.Name = "world"
    vf.BackgroundTransparency = 1
    vf.BorderSizePixel = 0
    vf.Size = UDim2.fromScale(1, 1)
    vf.Ambient = Color3.fromRGB(210, 210, 210)
    vf.LightColor = Color3.fromRGB(90, 90, 90)
    vf.LightDirection = Vector3.new(-0.4, -1, -0.3)
    vf.ZIndex = 1
    vf.Parent = stage

    local vfCam = Instance.new("Camera")
    vfCam.Parent = vf
    vf.CurrentCamera = vfCam

    local function corner2(parent, r)
        local c = Instance.new("UICorner")
        c.CornerRadius = UDim.new(0, r)
        c.Parent = parent
    end

    local function newCard()
        local box = Instance.new("Frame")
        box.BackgroundColor3 = Theme.red
        box.BackgroundTransparency = 0.86
        box.BorderSizePixel = 0
        box.ZIndex = 2
        box.Parent = stage
        local stroke = Instance.new("UIStroke")
        stroke.Thickness = 1
        stroke.Transparency = 0.05
        stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
        stroke.Parent = box

        local name = Instance.new("TextLabel")
        name.BackgroundTransparency = 1
        name.AnchorPoint = Vector2.new(0.5, 1)
        name.Size = UDim2.fromOffset(260, 15)
        name.Font = Enum.Font.ArialBold
        name.TextSize = 13
        name.RichText = true
        name.TextColor3 = Color3.new(1, 1, 1)
        name.TextStrokeTransparency = 0.45
        name.ZIndex = 3
        name.Parent = stage

        local pill = Instance.new("Frame")
        pill.AnchorPoint = Vector2.new(0.5, 0)
        pill.BackgroundColor3 = Color3.fromRGB(14, 14, 16)
        pill.BackgroundTransparency = 0.25
        pill.BorderSizePixel = 0
        pill.ZIndex = 3
        pill.Parent = stage
        corner2(pill, 3)
        local icon = Instance.new("ImageLabel")
        icon.BackgroundTransparency = 1
        icon.Position = UDim2.fromOffset(3, 2)
        icon.Size = UDim2.fromOffset(16, 16)
        icon.ZIndex = 4
        icon.Parent = pill
        local itemText = Instance.new("TextLabel")
        itemText.BackgroundTransparency = 1
        itemText.Position = UDim2.fromOffset(22, 0)
        itemText.Size = UDim2.new(1, -25, 1, 0)
        itemText.Font = Enum.Font.Arial
        itemText.TextSize = 12
        itemText.TextXAlignment = Enum.TextXAlignment.Left
        itemText.TextColor3 = Color3.fromRGB(235, 235, 235)
        itemText.ZIndex = 4
        itemText.Parent = pill
        local gear = {}
        for i = 1, GEAR_SLOTS do
            local g = Instance.new("ImageLabel")
            g.BackgroundTransparency = 1
            g.Size = UDim2.fromOffset(16, 16)
            g.ZIndex = 4
            g.Visible = false
            g.Parent = pill
            gear[i] = g
        end

        return { box = box, stroke = stroke, name = name, pill = pill, icon = icon, itemText = itemText, gear = gear }
    end

    local function hideCard(card)
        card.box.Visible = false
        card.name.Visible = false
        card.pill.Visible = false
    end

    local function destroyCard(card)
        card.box:Destroy()
        card.name:Destroy()
        card.pill:Destroy()
    end

    local WallESP = register({
        name = "WallESP",
        category = "Visual",
        settings = {
            teamCheck = true,
            range = 120,
            maxPlayers = 6,
            alpha = 0,
            box = true,
            label = false,
            wallTags = true,
            item = true,
            heldInModel = false,
            skin = false,
            skinPlayers = 0,
            skinRange = 48,
            cull = true,
            teamColors = true,
            enemy = Color3.fromRGB(230, 40, 40),
            friend = Color3.fromRGB(110, 230, 140),
            target = Color3.fromRGB(255, 215, 90),
        },
        entries = {},
        tag = function(self)
            return "Viewport"
        end,
    })

    local function dropEntry(self, id)
        local e = self.entries[id]
        if e then
            e.mirror:destroy()
            destroyCard(e.card)
            self.entries[id] = nil
        end
    end

    function WallESP.onRender(self)
        local s = self.settings
        local view = camera.ViewportSize
        local covered = hookState.gameWindowOpen()
        espGui.Enabled = not covered
        if covered then
            return
        end
        stage.Position = UDim2.fromOffset(0, 0)
        stage.Size = UDim2.fromOffset(view.X, view.Y)
        vfCam.CFrame = camera.CFrame
        vfCam.FieldOfView = camera.FieldOfView
        vf.ImageTransparency = s.alpha

        local mine = myTeam()
        local mx, my, mz = localPos()
        local picks = {}
        for _, rec in ipairs(Others.list()) do
            local model = rec.body and rec.body.model
            local player = rec.player
            local theirTeam = player and (player:GetAttribute("Team") or 0) or 0
            local friendly = mine ~= 0 and theirTeam == mine
            if model and model.Parent and not rec.dead
                and not (s.teamCheck and friendly)
                and (player == nil or player:GetAttribute("Spectator") ~= true) then
                local d = dist3(mx, my, mz, rec.x, rec.y, rec.z)
                if d <= s.range then
                    picks[#picks + 1] = { rec = rec, d = d, team = theirTeam, friendly = friendly, model = model }
                end
            end
        end
        table.sort(picks, function(a, b)
            return a.d < b.d
        end)

        local seen = {}
        local shown = 0
        for n, pick in ipairs(picks) do
            if n > s.maxPlayers then
                break
            end
            local rec = pick.rec
            local e = self.entries[rec.id]
            local wantSkin = (s.skin or n <= s.skinPlayers) and pick.d <= clamp(s.skinRange, 8, 400)
            local tint = (s.teamColors and pick.team ~= 0) and teamColor(pick.team)
                or (pick.friendly and s.friend or s.enemy)
            if e and e.model ~= pick.model then
                dropEntry(self, rec.id)
                e = nil
            end
            if e and e.skin ~= wantSkin then
                e.flipAt = e.flipAt or os.clock()
                if os.clock() - e.flipAt > 0.75 then
                    dropEntry(self, rec.id)
                    e = nil
                end
            elseif e then
                e.flipAt = nil
            end
            if not e then
                e = {
                    model = pick.model,
                    skin = wantSkin,
                    mirror = Mirror.new(pick.model, vf, rec.body, {
                        noItem = not s.heldInModel,
                        noTextures = not wantSkin,
                        tint = not wantSkin and tint or nil,
                    }),
                    card = newCard(),
                }
                self.entries[rec.id] = e
            end
            seen[rec.id] = true

            local card = e.card
            local hw, h = Physics.HALF_W, Physics.HEIGHT
            local x, y, z = drawnPos(rec)
            local bx, by, bw, bh = boxFromCorners({
                { x - hw, y, z - hw }, { x + hw, y, z - hw },
                { x - hw, y, z + hw }, { x + hw, y, z + hw },
                { x - hw, y + h, z - hw }, { x + hw, y + h, z - hw },
                { x - hw, y + h, z + hw }, { x + hw, y + h, z + hw },
            })
            if bx and (bx + bw < -40 or by + bh < -40 or bx > view.X + 40 or by > view.Y + 40) then
                bx = nil
            end
            local mir = e.mirror
            if bx or not s.cull then
                if mir.copy and mir.copy.Parent ~= vf then
                    mir.copy.Parent = vf
                end
                mir:sync()
                shown += 1
            elseif mir.copy and mir.copy.Parent then
                mir.copy.Parent = nil
                self.culled = (self.culled or 0) + 1
            end
            if bx then
                bx, by, bw, bh = smoothBox("w" .. rec.id, bx, by, bw, bh)
                local colour = (s.teamColors and pick.team ~= 0) and teamColor(pick.team)
                    or (pick.friendly and s.friend or s.enemy)
                if rec.id == killauraTargetId then
                    colour = s.target
                end
                card.box.Visible = s.box
                if s.box then
                    card.box.Position = UDim2.fromOffset(bx, by)
                    card.box.Size = UDim2.fromOffset(bw, bh)
                    card.box.BackgroundColor3 = colour
                    card.stroke.Color = colour
                end
                card.name.Visible = s.label
                if s.label then
                    local player = rec.player
                    local hp = player and (player:GetAttribute("Health") or MAX_HEALTH) or MAX_HEALTH
                    local who = player and player.Name or ("#" .. tostring(rec.id))
                    local text = string.format(
                        '<font color="#%s">%s</font> <font color="#55ff55">%.1f</font><font color="#ff4040">♥</font>',
                        colour:ToHex(), who, hp / 2)
                    if card.lastName ~= text then
                        card.lastName = text
                        card.name.Text = text
                    end
                    card.name.Position = UDim2.fromOffset(bx + bw * 0.5, by - 2)
                end
                local key, gear
                if s.item then
                    local now = os.clock()
                    if not e.gearAt or now - e.gearAt > 0.5 then
                        e.gearAt = now
                        e.gearKey, e.gear = gearOf(rec)
                    end
                    key, gear = e.gearKey, e.gear
                end
                if key or (gear and #gear > 0) then
                    local x = 3
                    local has = key and setIcon(card.icon, key) or false
                    card.icon.Visible = has
                    if has then
                        card.icon.Position = UDim2.fromOffset(x, 2)
                        x = x + 19
                    end
                    if key then
                        local label = itemLabel(key) or key
                        if card.lastLabel ~= label then
                            card.lastLabel = label
                            card.itemText.Text = label
                            card.labelWidth = measure(label, 12, Enum.Font.Arial)
                        end
                        card.itemText.Visible = true
                        card.itemText.Position = UDim2.fromOffset(x, 0)
                        local tw = card.labelWidth
                        card.itemText.Size = UDim2.fromOffset(tw + 2, 20)
                        x = x + tw + 6
                    else
                        card.itemText.Visible = false
                    end
                    local n = 0
                    for _, gk in ipairs(gear) do
                        if n >= GEAR_SLOTS then
                            break
                        end
                        local g = card.gear[n + 1]
                        if setIcon(g, gk) then
                            n = n + 1
                            g.Position = UDim2.fromOffset(x, 2)
                            g.Visible = true
                            x = x + 17
                        end
                    end
                    for i = n + 1, GEAR_SLOTS do
                        card.gear[i].Visible = false
                    end
                    card.pill.Size = UDim2.fromOffset(x + 2, 20)
                    card.pill.Position = UDim2.fromOffset(bx + bw * 0.5, by + bh + 3)
                    card.pill.Visible = true
                else
                    card.pill.Visible = false
                end
            else
                hideCard(card)
            end
        end

        for id in pairs(self.entries) do
            if not seen[id] then
                dropEntry(self, id)
            end
        end
        local vfOn = shown > 0
        if vf.Visible ~= vfOn then
            vf.Visible = vfOn
        end

        local force = hookState.wallTagForce or setmetatable({}, { __mode = "k" })
        hookState.wallTagForce = force
        for _, rec in ipairs(Others.list()) do
            local tag = rec.tag
            if tag then
                local want = s.wallTags and seen[rec.id] == true
                for _, l in ipairs({ tag.name, tag.hp }) do
                    if l and l.gui then
                        local real = l.realGui
                        if not real and want and typeof(l.gui) == "Instance" then
                            real = l.gui
                            l.realGui = real
                            l.gui = setmetatable({}, {
                                __index = function(_, k)
                                    return real[k]
                                end,
                                __newindex = function(_, k, v)
                                    local f = hookState.wallTagForce
                                    if f and f[real] and (k == "AlwaysOnTop" or k == "MaxDistance") then
                                        return
                                    end
                                    real[k] = v
                                end,
                            })
                        end
                        if real then
                            if want then
                                force[real] = true
                                if not real.AlwaysOnTop then
                                    real.AlwaysOnTop = true
                                end
                                if real.MaxDistance < 1e6 then
                                    real.MaxDistance = 1e7
                                end
                                if not real.Enabled then
                                    real.Enabled = true
                                end
                            elseif force[real] then
                                force[real] = nil
                            end
                        end
                    end
                end
            end
        end
    end

    function WallESP.showGameTags(self)
        local force = hookState.wallTagForce
        if force then
            table.clear(force)
        end
        for _, rec in ipairs(Others.list()) do
            local tag = rec.tag
            if tag then
                for _, l in ipairs({ tag.name, tag.hp }) do
                    local real = l and (l.realGui or l.gui)
                    if real and typeof(real) == "Instance" then
                        real.Enabled = true
                    end
                end
            end
        end
    end

    function WallESP.onDisable(self)
        for id in pairs(self.entries) do
            dropEntry(self, id)
        end
        espGui.Enabled = false
        self:showGameTags()
    end

    local hudFrame = Instance.new("Frame")
    hudFrame.Name = "target"
    hudFrame.AnchorPoint = Vector2.new(0.5, 0)
    hudFrame.BackgroundColor3 = Color3.fromRGB(16, 16, 18)
    hudFrame.BackgroundTransparency = 0.2
    hudFrame.BorderSizePixel = 0
    hudFrame.Visible = false
    hudFrame.Parent = gui
    corner2(hudFrame, 4)

    local portrait = Instance.new("ViewportFrame")
    portrait.BackgroundColor3 = Color3.fromRGB(34, 34, 38)
    portrait.BackgroundTransparency = 0
    portrait.BorderSizePixel = 0
    portrait.Ambient = Color3.fromRGB(230, 230, 230)
    portrait.LightColor = Color3.fromRGB(60, 60, 60)
    portrait.Parent = hudFrame
    corner2(portrait, 3)
    local portraitCam = Instance.new("Camera")
    portraitCam.FieldOfView = 30
    portraitCam.Parent = portrait
    portrait.CurrentCamera = portraitCam

    local function plainLabel(parent, font, size, colour, align)
        local l = Instance.new("TextLabel")
        l.BackgroundTransparency = 1
        l.BorderSizePixel = 0
        l.Font = font
        l.TextSize = size
        l.TextColor3 = colour
        l.TextXAlignment = align
        l.TextStrokeTransparency = 0.6
        l.Parent = parent
        return l
    end

    local hudName = plainLabel(hudFrame, Enum.Font.ArialBold, 15, Color3.fromRGB(230, 40, 40), Enum.TextXAlignment.Left)
    local hudWin = plainLabel(hudFrame, Enum.Font.ArialBold, 20, Color3.fromRGB(85, 255, 85), Enum.TextXAlignment.Right)
    local hudDiff = plainLabel(hudFrame, Enum.Font.Arial, 12, Color3.fromRGB(170, 170, 170), Enum.TextXAlignment.Right)

    local hudIcons = {}
    for i = 1, 1 + GEAR_SLOTS do
        local img = Instance.new("ImageLabel")
        img.BackgroundTransparency = 1
        img.BorderSizePixel = 0
        img.Parent = hudFrame
        hudIcons[i] = img
    end

    local barBg = Instance.new("Frame")
    barBg.BackgroundColor3 = Color3.fromRGB(44, 44, 48)
    barBg.BorderSizePixel = 0
    barBg.Parent = hudFrame
    local barFill = Instance.new("Frame")
    barFill.BackgroundColor3 = Color3.fromRGB(225, 20, 20)
    barFill.BorderSizePixel = 0
    barFill.Parent = barBg

    local Target = { face = nil, model = nil, rec = nil, seen = 0, hp = nil, built = 0, pop = 0, uiScale = Instance.new("UIScale") }
    Target.uiScale.Parent = hudFrame

    local function dropMirror()
        if Target.face then
            Target.face:Destroy()
        end
        Target.face, Target.model = nil, nil
    end

    local function buildFace(model, body)
        local parts = {}
        for _, d in ipairs(model:GetDescendants()) do
            if d:IsA("BasePart") then
                parts[#parts + 1] = d
            end
        end
        local head = parts[1]
        if not head then
            return nil
        end
        local skip = {}
        local item = body and body.item
        if item and type(item.parts) == "table" then
            for _, p in ipairs(item.parts) do
                skip[p] = true
            end
        end
        local size = head.Size.Y
        local reach = size * 0.75
        local base = head.CFrame
        local face = Instance.new("Model")
        for _, p in ipairs(parts) do
            if not skip[p] and (p.Position - head.Position).Magnitude <= reach then
                local was = p.Archivable
                p.Archivable = true
                local ok, c = pcall(p.Clone, p)
                p.Archivable = was
                if ok and c then
                    for _, s in ipairs(c:GetDescendants()) do
                        if s:IsA("LuaSourceContainer") then
                            s:Destroy()
                        end
                    end
                    c.Anchored = true
                    c.CFrame = base:ToObjectSpace(p.CFrame)
                    c.Parent = face
                end
            end
        end
        face.Parent = portrait
        portraitCam.FieldOfView = 12
        local dist = (size * 1.27 / 2) / math.tan(math.rad(6))
        portraitCam.CFrame = CFrame.lookAt(Vector3.new(0, 0, -dist), Vector3.zero)
        return face
    end

    local function updateTarget(aura)
        local now = os.clock()
        local rec = aura.target
        if rec then
            Target.rec = rec
            Target.seen = now
        end
        rec = Target.rec
        local dt = clamp(now - (Target.popAt or now), 0, 0.1)
        Target.popAt = now
        local popOn = aura.settings.hudPop ~= false
        if not aura.settings.targetHud or not HUD.visible or not rec or now - Target.seen > 1.2 or rec.dead then
            Target.pop = popOn and max(Target.pop - dt / 0.14, 0) or 0
            if Target.pop > 0 and hudFrame.Visible and HUD.visible then
                Target.uiScale.Scale = Target.pop * Target.pop
                return
            end
            Target.pop = 0
            hudFrame.Visible = false
            if Target.face and (not rec or now - Target.seen > 1.2) then
                dropMirror()
                Target.rec = nil
            end
            return
        end

        local sc = HUD.scale
        local function px(n)
            return floor(n * sc + 0.5)
        end
        local W, H = px(220), px(58)
        if not hudFrame.Visible then
            Target.pop = 0
        end
        Target.pop = popOn and min(Target.pop + dt / 0.22, 1) or 1
        local pt = Target.pop - 1
        Target.uiScale.Scale = 1 + 2.70158 * pt * pt * pt + 1.70158 * pt * pt
        hudFrame.Visible = true
        hudFrame.Size = UDim2.fromOffset(W, H)
        hudFrame.Position = UDim2.new(0.5, 0, 0.5, px(70) + floor(px(14) * (1 - Target.pop) + 0.5))

        local model = rec.body and rec.body.model
        if model ~= Target.model or (Target.face and #Target.face:GetChildren() == 0 and now - Target.built > 0.5) then
            dropMirror()
            if model and model.Parent then
                Target.model = model
                Target.built = now
                local ok, face = pcall(buildFace, model, rec.body)
                Target.face = ok and face or nil
            end
        end
        local ps = H - px(12)
        portrait.Position = UDim2.fromOffset(px(6), px(6))
        portrait.Size = UDim2.fromOffset(ps, ps)

        local left = px(6) + ps + px(8)
        local player = rec.player
        local hp = player and (player:GetAttribute("Health") or MAX_HEALTH) or MAX_HEALTH
        local myHp = LocalPlayer:GetAttribute("Health") or MAX_HEALTH
        local diff = myHp - hp

        hudName.Text = player and player.Name or ("#" .. tostring(rec.id))
        hudName.TextColor3 = Theme.hot
        barFill.BackgroundColor3 = Theme.hot
        hudName.TextSize = px(15)
        hudName.Position = UDim2.fromOffset(left, px(5))
        hudName.Size = UDim2.fromOffset(W - left - px(34), px(17))

        hudWin.Text = diff >= 0 and "W" or "L"
        hudWin.TextColor3 = diff >= 0 and Color3.fromRGB(85, 255, 85) or Color3.fromRGB(255, 85, 85)
        hudWin.TextSize = px(20)
        hudWin.Position = UDim2.fromOffset(W - px(38), px(3))
        hudWin.Size = UDim2.fromOffset(px(30), px(22))

        hudDiff.Text = string.format("%+.1f", diff)
        hudDiff.TextSize = px(12)
        hudDiff.Position = UDim2.fromOffset(W - px(58), px(25))
        hudDiff.Size = UDim2.fromOffset(px(50), px(14))

        local held, gear = gearOf(rec)
        local keys = { held or false }
        for i, gk in ipairs(gear) do
            keys[i + 1] = gk
        end
        local iconSize = px(14)
        local ix = left
        for i = 1, 1 + GEAR_SLOTS do
            local img = hudIcons[i]
            local key = keys[i]
            local has = key and setIcon(img, key)
            img.Visible = has and true or false
            if has then
                img.Position = UDim2.fromOffset(ix, px(25))
                img.Size = UDim2.fromOffset(iconSize, iconSize)
                ix = ix + iconSize + px(3)
            end
        end

        barBg.Position = UDim2.fromOffset(left, H - px(12))
        barBg.Size = UDim2.fromOffset(W - left - px(8), px(4))
        local frac = clamp(hp / MAX_HEALTH, 0, 1)
        Target.hp = Target.hp and (Target.hp + (frac - Target.hp) * 0.25) or frac
        barFill.Size = UDim2.fromScale(Target.hp, 1)
    end

    KillAura.settings.targetHud = true
    if KillAura.settings.hudPop == nil then
        KillAura.settings.hudPop = true
    end
    local auraRender = KillAura.onRender
    KillAura.onRender = function(self)
        auraRender(self)
        updateTarget(self)
    end
    local auraDisable = KillAura.onDisable
    KillAura.onDisable = function(self)
        auraDisable(self)
        Target.rec = nil
        Target.pop = 0
        dropMirror()
        hudFrame.Visible = false
    end

end

---------------------------------------------------------------------------
-- module : Animations
---------------------------------------------------------------------------

local STYLES = { "Guard", "Chop", "Slide", "Spin", "Push", "Twirl", "Helicopter", "Windmill", "Stab", "Swirl", "Swank", "Tap", "Flip" }

local Animations = register({
    name = "Animations",
    category = "Visual",
    key = nil,
    settings = {
        mode = "Guard",
        amount = 1,
        speed = 1,
        swordsOnly = true,
        guardWithAura = true,
        firstPersonWithAura = true,
        auraSync = true,
        hitTime = 0.5,
    },
    tag = function(self)
        return self.settings.mode
    end,
})
Animations.choices = { mode = STYLES }
Animations.looping = { Twirl = true, Helicopter = true, Flip = true }

local function heldIsSword()
    local held = Inv.held()
    local def = held and Items.defs[held.key]
    return def ~= nil and def.tool ~= nil and def.tool.kind == "sword"
end

local function pivotTurn(pivot, rot)
    return CFrame.new(pivot) * rot * CFrame.new(-pivot)
end

function Animations.shape(self, p)
    local s = self.settings
    if s.swordsOnly and not heldIsSword() then
        return p
    end
    if p.using and p.using ~= "block" then
        return p
    end
    local swing = p.swing or 0
    local now = os.clock()
    local sdt = clamp(now - (self.syncAt or now), 0, 0.1)
    self.syncAt = now
    local ph = self.syncPhase or 0
    local synced = false
    if s.auraSync and KillAura.enabled then
        local ls = KillAura.lastSwing
        local attacking = KillAura.target ~= nil and ls and ls.at and now - ls.at < 0.7
        if attacking or ph > 0 then
            ph = ph + sdt / clamp(s.hitTime or 0.5, 0.2, 1.5)
            if ph >= 1 then
                ph = attacking and ph % 1 or 0
            end
            synced = true
        end
    else
        ph = 0
    end
    self.syncPhase = ph
    if synced then
        swing = ph * ph * (3 - 2 * ph)
        self.syncFrames = (self.syncFrames or 0) + 1
    end
    local guard = s.guardWithAura and KillAura.enabled and KillAura.target ~= nil
    local looping = self.looping[s.mode]
    if swing <= 0 and not guard and not looping then
        if synced and (p.swing or 0) > 0 then
            local q = table.clone(p)
            q.swing = 0
            return q
        end
        return p
    end
    local q = table.clone(p)
    if synced then
        q.swing = swing
    end
    local amt = s.amount
    local style = table.find(STYLES, s.mode) or 1
    local spin = os.clock() * clamp(s.speed, 0.1, 6) * math.pi * 2
    local k = math.sin(math.sqrt(swing) * math.pi)
    local k2 = math.sin(swing * math.pi)
    local pivot = Vector3.new(0.56, -0.52, -0.72) * BLOCK
    local extra = CFrame.identity
    if style == 1 then
        q.using = "block"
        extra = pivotTurn(pivot, CFrame.Angles(math.rad(-35 * k * amt), math.rad(12 * k * amt), math.rad(-10 * k2 * amt)))
    elseif style == 2 then
        if guard and swing <= 0 then
            q.using = "block"
        end
        extra = pivotTurn(pivot, CFrame.Angles(math.rad(-55 * k * amt), 0, math.rad(-15 * k2 * amt)))
    elseif style == 3 then
        q.using = "block"
        extra = CFrame.new(Vector3.new(0.35, 0.1, -0.45) * BLOCK * k2 * amt)
    elseif style == 4 then
        if guard and swing <= 0 then
            q.using = "block"
        end
        extra = pivotTurn(pivot, CFrame.Angles(0, math.rad(-360 * swing), 0))
    elseif style == 5 then
        if guard and swing <= 0 then
            q.using = "block"
        end
        extra = CFrame.new(Vector3.new(0, 0, -0.7) * BLOCK * k * amt)
    elseif style == 6 then
        extra = pivotTurn(pivot, CFrame.Angles(0, -spin, 0) * CFrame.Angles(math.rad(-30 * k * amt), 0, 0))
    elseif style == 7 then
        extra = pivotTurn(pivot, CFrame.Angles(0, 0, spin) * CFrame.Angles(math.rad(-30 * k * amt), 0, 0))
    elseif style == 8 then
        extra = pivotTurn(pivot, CFrame.Angles(math.rad(-360 * swing), 0, 0))
    elseif style == 9 then
        extra = CFrame.new(Vector3.new(-0.15, 0.1, -0.9) * BLOCK * k * amt) * pivotTurn(pivot, CFrame.Angles(math.rad(-25 * k * amt), math.rad(15 * k * amt), 0))
    elseif style == 10 then
        local a = swing * math.pi * 2
        extra = CFrame.new(Vector3.new(math.cos(a) - 1, math.sin(a), 0) * 0.3 * BLOCK * amt) * pivotTurn(pivot, CFrame.Angles(0, 0, math.rad(-40 * k2 * amt)))
    elseif style == 11 then
        if guard and swing <= 0 then
            q.using = "block"
        end
        extra = pivotTurn(pivot, CFrame.Angles(math.rad(-30 * k * amt), math.rad(35 * k2 * amt), math.rad(60 * k * amt)))
    elseif style == 12 then
        extra = CFrame.new(Vector3.new(0, -0.3, 0) * BLOCK * k * amt) * pivotTurn(pivot, CFrame.Angles(math.rad(-18 * k * amt), 0, 0))
    else
        extra = pivotTurn(pivot, CFrame.Angles(-spin, 0, 0))
    end
    if q.using == "block" then
        q.swing = 0
    end
    q.bob = (p.bob or CFrame.identity) * extra
    return q
end


local SwordGlow = register({
    name = "SwordGlow",
    category = "Visual",
    key = nil,
    settings = {
        swordsOnly = true,
        thickness = 0.02,
        opacity = 0.9,
        pulse = true,
        color = Color3.fromHSV(0.6, 0.6, 1),
    },
    shells = {},
    used = 0,
})

local function handViewport()
    local f = hookState.origHandFrame or Hand.frame
    local vf = debug.getupvalue(f, 1)
    if typeof(vf) == "Instance" and vf:IsA("ViewportFrame") then
        return vf
    end
    return nil
end

function SwordGlow.layer(self, vf)
    local g = self.glowVF
    if g and g.Parent == vf.Parent then
        return g
    end
    if g then
        pcall(function()
            g:Destroy()
        end)
    end
    self.shells = {}
    g = Instance.new("ViewportFrame")
    g.Name = "isreal_glow"
    g.BackgroundTransparency = 1
    g.LightColor = Color3.new(0, 0, 0)
    g.LightDirection = Vector3.new(0, -1, 0)
    local cam = Instance.new("Camera")
    cam.Parent = g
    g.CurrentCamera = cam
    g.Parent = vf.Parent
    self.glowVF = g
    self.glowCam = cam
    return g
end

function SwordGlow.shell(self, i, g)
    local sh = self.shells[i]
    if not sh or sh.Parent ~= g then
        sh = Instance.new("Part")
        sh.Anchored = true
        sh.CanCollide = false
        sh.CanQuery = false
        sh.CanTouch = false
        sh.CastShadow = false
        sh.Material = Enum.Material.SmoothPlastic
        sh.TopSurface = Enum.SurfaceType.Smooth
        sh.BottomSurface = Enum.SurfaceType.Smooth
        sh.Color = Color3.new(1, 1, 1)
        sh.Parent = g
        self.shells[i] = sh
    end
    return sh
end

function SwordGlow.hideFrom(self, n)
    for i = n + 1, #self.shells do
        local sh = self.shells[i]
        if sh and sh.Transparency < 1 then
            sh.Transparency = 1
        end
    end
end

function SwordGlow.after(self)
    local vf = handViewport()
    if not vf or not vf.Visible or not vf.CurrentCamera then
        self:hideFrom(0)
        return
    end
    local g = self:layer(vf)
    if self.settings.swordsOnly and not heldIsSword() then
        g.Visible = false
        return
    end
    local s = self.settings
    g.Visible = true
    g.AnchorPoint = vf.AnchorPoint
    g.Position = vf.Position
    g.Size = vf.Size
    g.ZIndex = vf.ZIndex - 1
    local src = vf.CurrentCamera
    self.glowCam.FieldOfView = src.FieldOfView
    self.glowCam.CFrame = src.CFrame
    local pulse = s.pulse and (math.sin(os.clock() * 4) * 0.5 + 0.5) or 0.5
    g.ImageTransparency = clamp(1 - s.opacity * (0.75 + pulse * 0.5), 0, 1)
    g.Ambient = s.color
    local pad = Vector3.one * (s.thickness * 2)
    local n = 0
    for _, part in ipairs(vf:GetChildren()) do
        if part:IsA("BasePart") and part.Transparency < 1 then
            n = n + 1
            local sh = self:shell(n, g)
            sh.Size = part.Size + pad
            sh.CFrame = part.CFrame
            sh.Transparency = 0
        end
    end
    self:hideFrom(n)
end

function SwordGlow.onDisable(self)
    if self.glowVF then
        pcall(function()
            self.glowVF:Destroy()
        end)
    end
    self.glowVF, self.glowCam = nil, nil
    self.shells = {}
    local vf = handViewport()
    if vf then
        for _, c in ipairs(vf:GetChildren()) do
            if c.Name == "isreal_glow" then
                c:Destroy()
            end
        end
    end
end

local function installHandHook()
    hookState.animations = Animations
    hookState.glow = SwordGlow
    if hookState.handHooked then
        return
    end
    local origFrame = Hand.frame
    hookState.origHandFrame = origFrame
    Hand.frame = function(p, ...)
        local m = hookState.animations
        if m and m.enabled and type(p) == "table" then
            local ok, q = pcall(m.shape, m, p)
            if ok and q then
                p = q
            end
        end
        local r = table.pack(origFrame(p, ...))
        local g = hookState.glow
        if g and g.enabled then
            pcall(g.after, g)
        end
        return table.unpack(r, 1, r.n)
    end
    hookState.handHooked = true
end

---------------------------------------------------------------------------
-- module : Scaffold
---------------------------------------------------------------------------

local NEIGHBOURS = {
    { 0, -1, 0, 0, 1, 0 },
    { 0, 1, 0, 0, -1, 0 },
    { -1, 0, 0, 1, 0, 0 },
    { 1, 0, 0, -1, 0, 0 },
    { 0, 0, -1, 0, 0, 1 },
    { 0, 0, 1, 0, 0, -1 },
}

local Scaffold = register({
    name = "Scaffold",
    category = "World",
    key = Enum.KeyCode.V,
    settings = {
        thirdPerson = true,
        viewMode = 1,
        rotate = true,
        pitch = 80,
        snap45 = false,
        placeDelay = 1,
        lookahead = 3,
        keepY = true,
        autoSelect = true,
        counter = true,
        autoJump = true,
        sprint = true,
        onlyWhenNeeded = true,
        needTicks = 8,
        holdTicks = 6,
        preview = true,
        previewColor = Color3.fromRGB(255, 60, 60),
        buyBlocks = true,
        minBlocks = 32,
        buyTo = 64,
        buyItem = "wool",
        tower = true,
        towerPitch = 90,
        towerBoost = false,
        rotateHold = 8,
        facePitch = true,
        waitAim = true,
        aimWait = 2,
    },
    savedView = nil,
    savedSlot = nil,
    delay = 0,
    lockedY = nil,
    placed = 0,
    active = false,
    holdLeft = 0,
    tag = function(self)
        return "Brutality"
    end,
})

function Scaffold.onEnable(self)
    self.restoreSlot = nil
    if self.settings.thirdPerson then
        View.claim("Scaffold", self.settings.viewMode)
    end
    self.delay = 0
    self.lockedY = nil
    self.lastX, self.lastZ = nil, nil
    self.active = false
    self.holdLeft = 0
end

function Scaffold.onDisable(self)
    if self.previewPool then
        self.previewPool:finish()
    end
    View.release("Scaffold")
    if self.restoreSlot and Inv.sel ~= self.restoreSlot then
        pcall(Inv.select, self.restoreSlot)
    end
    self.restoreSlot = nil
    if self.counterUi then
        self.counterUi.frame.Visible = false
    end
    self.delay = 0
    self.lockedY = nil
end

function Scaffold.blockStock(self)
    local total, key = 0, nil
    local held = Inv.held()
    local hdef = held and Items.defs[held.key]
    if hdef and hdef.block and not hdef.ladder then
        key = held.key
    end
    for _, slot in pairs(Inv.slots) do
        if type(slot) == "table" and slot.key then
            local def = Items.defs[slot.key]
            if def and def.block and not def.ladder then
                total = total + (tonumber(slot.count) or 1)
                key = key or slot.key
            end
        end
    end
    return total, key
end

function Scaffold.counter(self)
    local ui = self.counterUi
    if ui and ui.frame.Parent then
        return ui
    end
    local frame = Instance.new("Frame")
    frame.Name = "blocks"
    frame.BackgroundTransparency = 1
    frame.AnchorPoint = Vector2.new(0.5, 0)
    frame.Parent = gui
    local icon = Instance.new("ImageLabel")
    icon.BackgroundTransparency = 1
    icon.Parent = frame
    local text, shadow = hudLabel(frame)
    text.TextXAlignment = Enum.TextXAlignment.Left
    text.TextColor3 = Color3.fromRGB(235, 235, 235)
    ui = { frame = frame, icon = icon, text = text, shadow = shadow, key = false }
    self.counterUi = ui
    return ui
end

function Scaffold.drawPreview(self)
    if not self.previewPool then
        self.previewPool = makePool("scaffoldPreview", "Line", function(d)
            d.Thickness = 2
            d.Transparency = 1
        end)
    end
    local pool = self.previewPool
    local held = Inv.held()
    local def = held and Items.defs[held.key]
    if not (self.settings.preview and def and def.block) or UIState.any() then
        pool:finish()
        return
    end
    local st = Controller.state()
    local fy = self:floorY(st)
    local fx, fz = floor(st.x), floor(st.z)
    local cell
    for i, c in ipairs(self:cells(st, fy)) do
        local ox, oz = self.lastX or fx, self.lastZ or fz
        if i == 2 then
            ox, oz = fx, fz
        end
        local bx, by, bz = self:plan(c[1], c[2], c[3], ox, oz)
        if bx then
            cell = { bx, by, bz }
            break
        end
    end
    if not cell then
        pool:finish()
        return
    end
    local pts = {}
    for i = 0, 7 do
        local sx, sy, sz = toScreen(cell[1] + (i % 2), cell[2] + floor(i / 4), cell[3] + (floor(i / 2) % 2))
        if sz <= 0 then
            pool:finish()
            return
        end
        pts[i + 1] = Vector2.new(sx, sy)
    end
    local pulse = 0.55 + 0.45 * (math.sin(os.clock() * 6) * 0.5 + 0.5)
    local colour = self.settings.previewColor
    for _, e in ipairs({ { 1, 2 }, { 2, 4 }, { 4, 3 }, { 3, 1 }, { 5, 6 }, { 6, 8 }, { 8, 7 }, { 7, 5 }, { 1, 5 }, { 2, 6 }, { 3, 7 }, { 4, 8 } }) do
        local line = pool:get()
        line.From = pts[e[1]]
        line.To = pts[e[2]]
        line.Color = colour
        line.Transparency = pulse
    end
    pool:finish()
end

function Scaffold.onRender(self)
    self:drawPreview()
    local ui = self:counter()
    if not self.settings.counter or not HUD.visible then
        ui.frame.Visible = false
        return
    end
    local total, key = self:blockStock()
    local size = unit("rowText")
    local iconSize = floor(size * 1.15 + 0.5)
    local label = "Blocks: " .. total
    local w = iconSize + 4 + measure(label, size, Theme.font) + 2
    ui.frame.Visible = true
    ui.frame.Position = UDim2.new(0.5, 0, 0.5, floor(26 * HUD.scale + 0.5))
    ui.frame.Size = UDim2.fromOffset(w, iconSize)
    if ui.key ~= (key or "") then
        ui.key = key or ""
        local ok = key and pcall(artIcon, ui.icon, key)
        ui.icon.Visible = ok and true or false
    end
    ui.icon.Size = UDim2.fromOffset(iconSize, iconSize)
    ui.text.Position = UDim2.fromOffset(iconSize + 4, 0)
    ui.text.Size = UDim2.new(1, -(iconSize + 4), 1, 0)
    ui.text.TextSize = size
    ui.text.Text = label
    ui.text.TextColor3 = total >= 32 and Color3.fromRGB(235, 235, 235)
        or (total >= 12 and Color3.fromRGB(255, 210, 80) or Color3.fromRGB(255, 85, 85))
    syncShadow(ui.text, ui.shadow, label)
end

local function isAir(x, y, z)
    return World:get(x, y, z) == Blocks.AIR
end

local function isSolid(x, y, z)
    local id = World:get(x, y, z)
    local def = id and World.blocks[id]
    return def ~= nil and def.solid == true
end

function Scaffold.floorY(self, st)
    local fy = floor(st.y) - 1
    if not self.settings.keepY then
        return fy
    end
    if st.onGround or self.lockedY == nil or fy < self.lockedY - 2 then
        self.lockedY = fy
    end
    return self.lockedY
end

function Scaffold.cells(self, st, fy)
    local fx, fz = floor(st.x), floor(st.z)
    local list = { { fx, fy, fz } }
    local mx, mz = st.mx or 0, st.mz or 0
    if mx * mx + mz * mz > 0.0004 then
        local t = self.settings.lookahead
        local ax, az = floor(st.x + mx * t), floor(st.z + mz * t)
        if abs(ax - fx) + abs(az - fz) == 1 then
            list[2] = { ax, fy, az }
        end
    end
    return list
end

function Scaffold.supportFor(self, tx, ty, tz)
    if not isAir(tx, ty, tz) then
        return nil
    end
    for _, n in ipairs(NEIGHBOURS) do
        local sx, sy, sz = tx + n[1], ty + n[2], tz + n[3]
        if isSolid(sx, sy, sz) then
            return sx, sy, sz, n[4], n[5], n[6]
        end
    end
    return nil
end

function Scaffold.plan(self, tx, ty, tz, fromX, fromZ)
    local sx, sy, sz, nx, ny, nz = self:supportFor(tx, ty, tz)
    if sx then
        return tx, ty, tz, sx, sy, sz, nx, ny, nz
    end
    local dx = tx - fromX
    local dz = tz - fromZ
    local bridges = {}
    if dx ~= 0 then
        bridges[#bridges + 1] = { tx - (dx > 0 and 1 or -1), tz }
    end
    if dz ~= 0 then
        bridges[#bridges + 1] = { tx, tz - (dz > 0 and 1 or -1) }
    end
    for _, c in ipairs(bridges) do
        local ax, ay, az, anx, any, anz = self:supportFor(c[1], ty, c[2])
        if ax then
            return c[1], ty, c[2], ax, ay, az, anx, any, anz
        end
    end
    return nil
end

function Scaffold.check(self, bx0, by0, bz0, sx, sy, sz, nx, ny, nz, def)
    local bx, by, bz, blockId = Build.target(World, Blocks.id, sx, sy, sz, nx, ny, nz, def)
    if not bx or bx ~= bx0 or by ~= by0 or bz ~= bz0 then
        return nil
    end
    if Build.blocked(World.blocks[blockId], bx, by, bz, entityPositions()) then
        return nil
    end
    if LocalPlayer:GetAttribute("DevBuild") ~= true and not Map.canBuild(bx, by, bz) then
        return nil
    end
    return blockId
end

function Scaffold.pickTarget(self, st, fy, towering, def)
    if towering and not st.onGround then
        local tx, tz = floor(st.x), floor(st.z)
        if isAir(tx, fy, tz) then
            local sx, sy, sz, nx, ny, nz = self:supportFor(tx, fy, tz)
            if sx and self:check(tx, fy, tz, sx, sy, sz, nx, ny, nz, def) then
                return { tx, fy, tz, sx, sy, sz, nx, ny, nz, tower = true }
            end
        end
    end
    if not self.lastX then
        self.lastX, self.lastZ = floor(st.x), floor(st.z)
    end
    local fx, fz = floor(st.x), floor(st.z)
    if (fx ~= self.lastX or fz ~= self.lastZ) and not isAir(fx, fy, fz) then
        self.lastX, self.lastZ = fx, fz
    end
    for i, c in ipairs(self:cells(st, fy)) do
        local ox, oz = self.lastX, self.lastZ
        if i == 2 then
            ox, oz = fx, fz
        end
        local bx, by, bz, sx, sy, sz, nx, ny, nz = self:plan(c[1], c[2], c[3], ox, oz)
        if bx and self:check(bx, by, bz, sx, sy, sz, nx, ny, nz, def) then
            return { bx, by, bz, sx, sy, sz, nx, ny, nz }
        end
    end
    return nil
end

function Scaffold.requestRotation(self, st, t, towering)
    local s = self.settings
    local mx, mz = st.mx or 0, st.mz or 0
    local yaw
    if mx * mx + mz * mz > 0.0004 then
        yaw = deg(atan2(mx, -mz))
    else
        yaw = st.yaw + 180
    end
    if s.snap45 then
        yaw = floor((yaw + 22.5) / 45) * 45
    end
    local pitch = s.pitch
    if towering then
        pitch = clamp(s.towerPitch, 60, 90)
    elseif s.facePitch and t then
        local px = t[4] + 0.5 + t[7] * 0.5
        local py = t[5] + 0.5 + t[8] * 0.5
        local pz = t[6] + 0.5 + t[9] * 0.5
        local _, p = Aim.toward(st.x, st.y + Physics.EYE, st.z, px, py, pz)
        pitch = clamp(p, 45, 90)
    end
    Aim.request(yaw, pitch, 1)
    local p = Aim.pending
    if p and p.priority == 1 then
        p.scaffold = true
    end
end

function Scaffold.place(self, bx0, by0, bz0, sx, sy, sz, nx, ny, nz, def)
    local blockId = Scaffold.check(Scaffold, bx0, by0, bz0, sx, sy, sz, nx, ny, nz, def)
    if not blockId then
        return false
    end
    local bx, by, bz = bx0, by0, bz0
    local devBuild = LocalPlayer:GetAttribute("DevBuild") == true
    local taken = Inv.act("place", sx, sy, sz, nx, ny, nz)
    if not devBuild then
        Inv.predictTake(taken, Inv.sel, 1)
        Hand.resetEquip()
    end
    World:edit(bx, by, bz, blockId, true)
    WorldRender.update(bx, by, bz)
    Sound.placeBlock(World.blocks[blockId], bx, by, bz)
    Controller.swing()
    self.placed = self.placed + 1
    return true
end

function Scaffold.buyTick(self)
    local s = self.settings
    if not s.buyBlocks or self.buyBusy or os.clock() < (self.buyNextAt or 0) or not inGame() then
        return
    end
    self.buyNextAt = os.clock() + 0.25
    local stock = self:blockStock()
    local lo = clamp(s.minBlocks, 0, 512)
    if not self.refilling and stock >= lo then
        return
    end
    if stock >= max(lo, clamp(s.buyTo, 1, 576)) then
        self.refilling = false
        return
    end
    self.refilling = true
    self.shopMod = self.shopMod or need(Shared, "Shop")
    local def = self.shopMod.ITEMS[s.buyItem] or self.shopMod.ITEMS.wool
    if not (def and def.give) then
        return
    end
    if self.villagers == nil then
        local okV, V = pcall(require, ClientFolder:FindFirstChild("Villagers"))
        self.villagers = okV and V or false
    end
    if not self.villagers then
        return
    end
    local st = Controller.state()
    local near
    for _, e in ipairs(self.villagers.entities()) do
        if e.kind == "shop" and e.x and sqrt((e.x - st.x) ^ 2 + (e.z - st.z) ^ 2) <= 7 then
            near = true
            break
        end
    end
    if not near then
        return
    end
    local match = Subject.match
    local mode = (Teams.MODES[match and match:GetAttribute("Mode") or "solo"] or Teams.MODES.solo).prices
    local cur, amt = self.shopMod.price(def, mode)
    local have = 0
    for i = 1, 45 do
        local sl = Inv.slots[i]
        if sl and sl.key == cur then
            have += sl.count or 1
        end
    end
    if not amt or have < amt then
        self.refilling = false
        return
    end
    self.buyBusy = true
    task.spawn(function()
        pcall(setthreadidentity, 2)
        pcall(Inv.act, "buy", def.id)
        local t0 = os.clock()
        local bought = false
        while os.clock() - t0 < 1.2 do
            task.wait(0.05)
            if self:blockStock() > stock then
                bought = true
                break
            end
        end
        if bought then
            self.blocksBought = (self.blocksBought or 0) + 1
            self.buyNextAt = os.clock() + 0.15
        else
            self.buyRefused = (self.buyRefused or 0) + 1
            self.buyNextAt = os.clock() + 2
        end
        self.buyBusy = false
    end)
end

function Scaffold.onTick(self)
    self:buyTick()
    if self.delay > 0 then
        self.delay = self.delay - 1
    end
    if UIState.any() or LocalPlayer:GetAttribute("Dead") == true then
        return
    end

    local st = Controller.state()
    local active = self:updateActive(st)
    local towering = self.settings.tower and (UserInputService:IsKeyDown(Enum.KeyCode.Space) or hookState.towerTest == true)
        and not UserInputService:GetFocusedTextBox()
    if towering ~= (self.towering == true) then
        self.towering = towering
        hudDirty = true
    end
    if towering then
        active = true
    end
    if self.settings.autoSelect then
        if active and not heldBlockItem() then
            local slot = findBlockSlot()
            if slot then
                if not self.restoreSlot then
                    self.restoreSlot = Inv.sel
                end
                pcall(Inv.select, slot)
            end
        elseif not active and self.restoreSlot and st.onGround then
            if Inv.sel ~= self.restoreSlot then
                pcall(Inv.select, self.restoreSlot)
            end
            self.restoreSlot = nil
        end
    end
    local held = Inv.held()
    local def = held and Items.defs[held.key]
    if not (def and def.block) then
        return
    end

    local fyNow = self:floorY(st)
    if towering then
        fyNow = floor(st.y) - 1
        self.lockedY = fyNow
    end
    local sset = self.settings
    local target = self:pickTarget(st, fyNow, towering, def)
    if sset.rotate then
        if target then
            self.rotLeft = max(floor(sset.rotateHold), 1)
            self.rotTarget = target
        elseif (self.rotLeft or 0) > 0 then
            self.rotLeft = self.rotLeft - 1
        end
        if (self.rotLeft or 0) > 0 then
            self:requestRotation(st, target or self.rotTarget, towering)
        else
            self.rotTarget = nil
        end
    end

    if self.delay > 0 or not target then
        self.aimWaited = 0
        return
    end
    if sset.rotate and sset.waitAim then
        local last = Aim.last
        if not (last and last.scaffold) and (self.aimWaited or 0) < clamp(sset.aimWait, 0, 10) then
            self.aimWaited = (self.aimWaited or 0) + 1
            self.aimWaits = (self.aimWaits or 0) + 1
            return
        end
    end
    self.aimWaited = 0
    if self:place(target[1], target[2], target[3], target[4], target[5], target[6], target[7], target[8], target[9], def) then
        self.delay = sset.placeDelay
        if target.tower then
            self.towerPlaced = (self.towerPlaced or 0) + 1
            if sset.towerBoost and (st.my or 0) < 0.42 then
                st.my = 0.42
            end
        end
    end
end

---------------------------------------------------------------------------
-- module : Nuker
---------------------------------------------------------------------------

local Nuker = register({
    name = "Nuker",
    category = "World",
    key = Enum.KeyCode.Z,
    settings = {
        range = 6,
        bedsOnly = true,
        onlyBed = true,
        skipOwnBed = true,
        livingTeamsOnly = true,
        rotate = true,
        swing = true,
        breakSlack = 1,
        coverFallback = true,
        rayClear = true,
        parallel = false,
        peek = true,
        peekReach = 4,
        bed = true,
        bedReach = 4.5,
        bedEye = 0.8,
        thirdPerson = true,
        progressBar = true,
        legit = false,
        autoTool = true,
        keepSword = true,
        buyTools = true,
        preBuy = false,
        toolMax = 2,
        confirmTicks = 30,
        preview = false,
        showTarget = true,
        bedColor = Color3.fromRGB(230, 30, 30),
        blockColor = Color3.fromRGB(255, 200, 60),
    },
    shown = nil,
    previewBreaks = 0,
    progress = nil,
    cooldown = 0,
    pendingConfirm = nil,
    rejected = {},
    accepted = 0,
    rejects = 0,
    lastReq = nil,
    aimKey = nil,
    waits = 0,
    digging = nil,
    offX = 0,
    offY = 0,
    offZ = 0,
    peekTick = 0,
    phaseOk = 0,
    phaseRejects = 0,
    phaseLog = {},
    tag = function(self)
        local what = self.digging or "idle"
        if self.settings.preview then
            return string.format("preview %s | %d local", what, self.previewBreaks)
        end
        if self.noParallel then
            what = what .. " seq"
        end
        if self.settings.onlyBed then
            return what
        end
        return string.format("%s | %d ok %d rej", what, self.accepted, self.rejects)
    end,
})

local SERVER_DIG_RANGE = sqrt(Build.SERVER_DIG_DIST_SQ) - 0.4
hookState.nukerMod = Nuker
if not hookState.nukerTpConn then
    hookState.nukerTpConn = Remotes.Teleport.OnClientEvent:Connect(function()
        local m = hookState.nukerMod
        if m then
            m.offX, m.offY, m.offZ = 0, 0, 0
            m.peekSpot, m.peekCache = nil, nil
        end
    end)
end

local nukerBoxPool = makePool("nukerBox", "Line", function(d)
    d.Thickness = 2
    d.Transparency = 1
end)

local CUBE_EDGES = {
    { 1, 2 }, { 2, 4 }, { 4, 3 }, { 3, 1 },
    { 5, 6 }, { 6, 8 }, { 8, 7 }, { 7, 5 },
    { 1, 5 }, { 2, 6 }, { 3, 7 }, { 4, 8 },
}

function Nuker.barUi(self)
    local b = self.bar
    if b and b.root.Parent then
        return b
    end
    local root = Instance.new("Frame")
    root.Name = "isreal_nukerbar"
    root.BackgroundTransparency = 1
    root.AnchorPoint = Vector2.new(0.5, 0)
    root.Visible = false
    root.Parent = gui
    local back = Instance.new("Frame")
    back.BorderSizePixel = 0
    back.BackgroundColor3 = Color3.new(0, 0, 0)
    back.BackgroundTransparency = 0.45
    back.Parent = root
    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.new(1, 1, 1)
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = back
    local fill = Instance.new("Frame")
    fill.BorderSizePixel = 0
    fill.Parent = back
    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.TextColor3 = Color3.new(1, 1, 1)
    label.TextStrokeTransparency = 0.2
    label.Font = Theme.font
    label.Parent = root
    b = { root = root, back = back, fill = fill, stroke = stroke, label = label, shown = 0 }
    self.bar = b
    return b
end

function Nuker.drawBar(self)
    local prog = self.progress
    local frac
    if self.pendingConfirm then
        frac = 1
    elseif prog and not self.settings.preview then
        frac = clamp(prog.dmg, 0, 1)
    end
    if not (self.settings.progressBar and frac) then
        if self.bar then
            self.bar.root.Visible = false
            self.bar.shown = 0
        end
        return
    end
    local b = self:barUi()
    local sc = HUD.scale
    local vp = camera.ViewportSize
    local w, h = floor(min(vp.X * 0.42, 460 * sc)), max(6, floor(9 * sc))
    local th = floor(17 * sc)
    b.root.Size = UDim2.fromOffset(w, h + th + 4)
    b.root.Position = UDim2.new(0.5, 0, 0.5, -floor(h + th + 70 * sc))
    b.back.Size = UDim2.fromOffset(w, h)
    b.stroke.Thickness = max(1, floor(2 * sc))
    b.shown = b.shown + (frac - b.shown) * 0.35
    if frac >= 1 then
        b.shown = 1
    end
    b.fill.Size = UDim2.fromOffset(floor(w * b.shown + 0.5), h)
    b.fill.BackgroundColor3 = Theme.red
    b.label.Size = UDim2.fromOffset(w, th)
    b.label.Position = UDim2.fromOffset(0, h + 4)
    b.label.TextSize = th
    b.label.Text = string.format("Nuker (%d%%)", floor(frac * 100 + 0.5))
    b.root.Visible = true
end

function Nuker.onRender(self)
    self:drawBar()
    local t = self.shown
    if not (self.settings.showTarget and t) or os.clock() - t.at > 0.5 then
        nukerBoxPool:finish()
        return
    end
    local pts = {}
    for i = 0, 7 do
        local x = t.x + (i % 2)
        local z = t.z + (floor(i / 2) % 2)
        local y = t.y + floor(i / 4)
        local sx, sy, sz = toScreen(x, y, z)
        if sz <= 0 then
            nukerBoxPool:finish()
            return
        end
        pts[i + 1] = Vector2.new(sx, sy)
    end
    local prog = self.progress
    local frac = (prog and prog.x == t.x and prog.y == t.y and prog.z == t.z) and clamp(prog.dmg, 0, 1) or 0
    local base = t.bed and self.settings.bedColor or self.settings.blockColor
    local colour = base:Lerp(Color3.new(1, 1, 1), frac * 0.6)
    for _, e in ipairs(CUBE_EDGES) do
        local line = nukerBoxPool:get()
        line.From = pts[e[1]]
        line.To = pts[e[2]]
        line.Color = colour
    end
    nukerBoxPool:finish()
end
local f32 = Items.f32 or function(v) return v end

local function cellKey(x, y, z)
    return x .. "," .. y .. "," .. z
end

function Nuker.onEnable(self)
    self.progress = nil
    self.batch, self.batchCheck, self.noParallel = nil, nil, nil
    self.cooldown = 0
    self.pendingConfirm = nil
end

function Nuker.view(self, on)
    on = on and self.settings.thirdPerson and not self.settings.preview
    if on and not self.viewHeld then
        View.claim("Nuker", 1)
        self.viewHeld = true
    elseif not on and self.viewHeld then
        View.release("Nuker")
        self.viewHeld = false
    end
end

function Nuker.onDisable(self)
    self:view(false)
    if self.bar then
        self.bar.root:Destroy()
        self.bar = nil
    end
    self.offX, self.offY, self.offZ = 0, 0, 0
    self.peekSpot, self.peekCache = nil, nil
    self.shown = nil
    self.batch = nil
    nukerBoxPool:finish()
    self.progress = nil
    self.pendingConfirm = nil
    self.lastReq, self.aimKey = nil, nil
    self.digging = nil
    self.plan = nil
    if self.restoreSlot and Inv.sel ~= self.restoreSlot then
        pcall(Inv.select, self.restoreSlot)
    end
    self.restoreSlot = nil
end

local function bedOwnerOf(x, y, z)
    local ok, owner = pcall(Map.bedOwner, x, y, z)
    if ok and type(owner) == "number" then
        return owner
    end
    return nil
end

local function teamInPlay(owner)
    if not owner then
        return false
    end
    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= LocalPlayer and p:GetAttribute("Team") == owner and p:GetAttribute("Spectator") ~= true then
            return true
        end
    end
    return false
end

local function bedAliveOnServer(owner)
    local match = Subject.match
    if not (match and owner) then
        return nil
    end
    local ok, v = pcall(function()
        return match:GetAttribute("Bed" .. owner)
    end)
    if ok then
        return v
    end
    return nil
end

function Nuker.breakable(self, x, y, z)
    local id = World:get(x, y, z)
    if not id or id == Blocks.AIR then
        return nil
    end
    local def = World.blocks[id]
    if not def or not def.solid then
        return nil
    end
    local isBed = def.bed ~= nil
    if self.settings.bedsOnly and not isBed then
        return nil
    end
    if isBed then
        local owner = bedOwnerOf(x, y, z)
        if self.settings.skipOwnBed and owner == myTeam() then
            return nil
        end
        if owner and bedAliveOnServer(owner) == false then
            return nil
        end
        if self.settings.livingTeamsOnly and not teamInPlay(owner) then
            return nil
        end
        return def
    end
    if World:isPlaced(x, y, z) or LocalPlayer:GetAttribute("DevBuild") == true then
        return def
    end
    return nil
end

function Nuker.collect(self)
    local px, py, pz = localPos()
    local ex, ey, ez = px, py + Physics.EYE, pz
    local r = self:maxReach()
    if self.settings.bedsOnly and Map.bases then
        local out, listed = {}, false
        for _, base in pairs(Map.bases) do
            for _, cell in ipairs({ base.bedHead, base.bedFoot }) do
                if type(cell) == "table" then
                    local x, y, z = cell.x or cell[1], cell.y or cell[2], cell.z or cell[3]
                    if type(x) == "number" then
                        listed = true
                        x, y, z = floor(x), floor(y), floor(z)
                        local d = dist3(ex, ey, ez, x + 0.5, y + 0.5, z + 0.5)
                        if d <= r then
                            local def = self:breakable(x, y, z)
                            if def then
                                out[#out + 1] = { x = x, y = y, z = z, def = def, d = d, bed = def.bed ~= nil }
                            end
                        end
                    end
                end
            end
        end
        if listed then
            table.sort(out, function(a, b)
                return a.d < b.d
            end)
            return out
        end
    end
    local ri = floor(r) + 1
    local cx, cy, cz = floor(px), floor(py), floor(pz)
    local out = {}
    for x = cx - ri, cx + ri do
        for y = cy - ri, cy + ri do
            for z = cz - ri, cz + ri do
                local d = dist3(ex, ey, ez, x + 0.5, y + 0.5, z + 0.5)
                if d <= r then
                    local def = self:breakable(x, y, z)
                    if def then
                        out[#out + 1] = { x = x, y = y, z = z, def = def, d = d, bed = def.bed ~= nil }
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.bed ~= b.bed then
            return a.bed
        end
        return a.d < b.d
    end)
    return out
end

function Nuker.coverFor(self, cell)
    local c = self.coverCache
    local now = os.clock()
    if c and c.x == cell.x and c.y == cell.y and c.z == cell.z and now - c.at < 0.25 then
        local r = c.result
        if not r or World:get(r.x, r.y, r.z) ~= Blocks.AIR then
            return r
        end
    end
    local r = self:coverSearch(cell)
    self.coverCache = { x = cell.x, y = cell.y, z = cell.z, at = now, result = r }
    return r
end

function Nuker.coverSearch(self, cell)
    local px, py, pz = localPos()
    local ex, ey, ez = px, py + Physics.EYE, pz
    local held = Inv.held()
    local function key(x, y, z)
        return ((x + 256) * 512 + (y + 256)) * 512 + (z + 256)
    end
    local memoT, memoD = {}, {}
    local devBuild = LocalPlayer:GetAttribute("DevBuild") == true
    local rawKind
    local function kind(x, y, z)
        local k = ((x + 256) * 512 + (y + 256)) * 512 + (z + 256)
        local t = memoT[k]
        if t then
            return t, memoD[k]
        end
        local d
        t, d = rawKind(x, y, z)
        memoT[k], memoD[k] = t, d
        return t, d
    end
    rawKind = function(x, y, z)
        local id = World:get(x, y, z)
        if id == nil then
            return "wall"
        end
        if id == Blocks.AIR then
            return "air"
        end
        local def = World.blocks[id]
        if not def then
            return "wall"
        end
        if def.bed then
            return "bed", def
        end
        if not def.solid then
            return "air"
        end
        if not devBuild and not Map.canBuild(x, y, z) then
            return "wall"
        end
        local h = Items.relHardness(held, def, true, nil) or 0
        if h <= 0 then
            return "wall"
        end
        return "solid", def
    end
    local DIRS = { { 1, 0, 0 }, { -1, 0, 0 }, { 0, 0, 1 }, { 0, 0, -1 }, { 0, 1, 0 }, { 0, -1, 0 } }

    local open = {}
    do
        local sx, sy, sz = floor(px), floor(py), floor(pz)
        local queue, head = {}, 1
        for _, c in ipairs({ { sx, sy, sz }, { sx, floor(ey), sz } }) do
            if kind(c[1], c[2], c[3]) == "air" and not open[key(c[1], c[2], c[3])] then
                open[key(c[1], c[2], c[3])] = true
                queue[#queue + 1] = c
            end
        end
        while head <= #queue and #queue < 1500 do
            local c = queue[head]
            head = head + 1
            for _, d in ipairs(DIRS) do
                local x, y, z = c[1] + d[1], c[2] + d[2], c[3] + d[3]
                local k = key(x, y, z)
                if not open[k] and abs(x - sx) <= 7 and abs(y - sy) <= 5 and abs(z - sz) <= 7 then
                    if kind(x, y, z) == "air" then
                        open[k] = true
                        queue[#queue + 1] = { x, y, z }
                    end
                end
            end
        end
    end

    local bx, by, bz = cell.x, cell.y, cell.z
    local cost, parent = {}, {}
    local deque, head, tail = {}, 0, 0
    local function pushFront(n)
        head = head - 1
        deque[head] = n
    end
    local function pushBack(n)
        deque[tail] = n
        tail = tail + 1
    end
    local bedCells = { { bx, by, bz } }
    for _, d in ipairs(DIRS) do
        local x, y, z = bx + d[1], by + d[2], bz + d[3]
        if kind(x, y, z) == "bed" then
            bedCells[#bedCells + 1] = { x, y, z }
        end
    end
    for _, c in ipairs(bedCells) do
        local k = key(c[1], c[2], c[3])
        cost[k] = 0
        pushBack({ c[1], c[2], c[3], 0, k })
    end

    local best, bestCost, bestD = nil, nil, huge
    local visited = 0
    while head < tail and visited < 1500 do
        local n = deque[head]
        deque[head] = nil
        head = head + 1
        local c = n[4]
        if cost[n[5]] == c then
            if bestCost and c > bestCost then
                break
            end
            visited = visited + 1
            for _, d in ipairs(DIRS) do
                local x, y, z = n[1] + d[1], n[2] + d[2], n[3] + d[3]
                if abs(x - bx) <= 5 and abs(z - bz) <= 5 and y >= by - 1 and y <= by + 5 then
                    local k = key(x, y, z)
                    local t = kind(x, y, z)
                    if t ~= "wall" and t ~= "bed" then
                        local nc = c + (t == "solid" and 1 or 0)
                        if open[k] then
                            if n[4] == 0 and cost[n[5]] == 0 and kind(n[1], n[2], n[3]) == "bed" then
                                return nil
                            end
                            if not bestCost or c <= bestCost then
                                local fx, fy, fz = n[1], n[2], n[3]
                                local fk = kind(fx, fy, fz)
                                if fk == "solid" then
                                    local dd = dist3(ex, ey, ez, fx + 0.5, fy + 0.5, fz + 0.5)
                                    if not bestCost or c < bestCost or dd < bestD then
                                        local _, def = kind(fx, fy, fz)
                                        best = { x = fx, y = fy, z = fz, def = def, d = dd, bed = false }
                                        bestCost, bestD = c, dd
                                    end
                                elseif fk == "air" and c == 0 then
                                    return nil
                                end
                            end
                        elseif cost[k] == nil or nc < cost[k] then
                            cost[k] = nc
                            parent[k] = n[5]
                            local node = { x, y, z, nc, k }
                            if nc == c then
                                pushFront(node)
                            else
                                pushBack(node)
                            end
                        end
                    end
                end
            end
        end
    end
    if best then
        return best
    end
    return false
end

Nuker.TOOL_ATTR = { pickaxe = "PickTier", axe = "AxeTier" }

function Nuker.noteNeed(self, def, st)
    if not self.settings.buyTools or os.clock() < (self.needCheckAt or 0) then
        return
    end
    self.needCheckAt = os.clock() + 0.5
    self.shopMod = self.shopMod or need(Shared, "Shop")
    local have = Items.relHardness(nil, def, st.onGround, st.effects) or 0
    for i = 1, 36 do
        local slot = Inv.slots[i]
        if slot and slot.key then
            have = max(have, Items.relHardness(slot, def, st.onGround, st.effects) or 0)
        end
    end
    self.need = self.need or {}
    for tool, attr in pairs(Nuker.TOOL_ATTR) do
        local item = self.shopMod.ITEMS[tool]
        local tierDef = item and self.shopMod.offer(item, LocalPlayer:GetAttribute(attr) or 0)
        if tierDef and tierDef.give then
            local rel = Items.relHardness({ key = tierDef.give, count = 1, ench = tierDef.ench }, def, st.onGround, st.effects) or 0
            if rel > have * 1.25 + 1e-6 then
                self.need[tool] = os.clock()
            end
        end
    end
end

function Nuker.toolTick(self)
    local s = self.settings
    if not s.buyTools or self.toolBusy or os.clock() < (self.toolNextAt or 0) or not inGame() then
        return
    end
    self.toolNextAt = os.clock() + 0.25
    self.shopMod = self.shopMod or need(Shared, "Shop")
    if not self.villagers then
        local okV, V = pcall(require, ClientFolder:FindFirstChild("Villagers"))
        self.villagers = okV and V or false
    end
    if not self.villagers then
        return
    end
    local st = Controller.state()
    local near
    for _, e in ipairs(self.villagers.entities()) do
        if e.kind == "shop" and e.x and sqrt((e.x - st.x) ^ 2 + (e.z - st.z) ^ 2) <= 7 then
            near = true
            break
        end
    end
    if not near then
        return
    end
    local match = Subject.match
    local mode = (Teams.MODES[match and match:GetAttribute("Mode") or "solo"] or Teams.MODES.solo).prices
    self.need = self.need or {}
    for tool, attr in pairs(Nuker.TOOL_ATTR) do
        local tier = LocalPlayer:GetAttribute(attr) or 0
        local fresh = os.clock() - (self.need[tool] or -1e9) < 180
        local want = fresh or (s.preBuy and tier < 1)
        local item = self.shopMod.ITEMS[tool]
        if want and item and tier < clamp(s.toolMax, 1, #item.tiers) then
            local tierDef = self.shopMod.offer(item, tier)
            local cur, amt = self.shopMod.price(tierDef, mode)
            local n = 0
            for i = 1, 45 do
                local sl = Inv.slots[i]
                if sl and sl.key == cur then
                    n += sl.count or 1
                end
            end
            if amt and n >= amt then
                self.toolBusy = true
                task.spawn(function()
                    pcall(setthreadidentity, 2)
                    pcall(Inv.act, "buy", tool)
                    local t0 = os.clock()
                    while os.clock() - t0 < 1.2 and (LocalPlayer:GetAttribute(attr) or 0) <= tier do
                        task.wait(0.05)
                    end
                    if (LocalPlayer:GetAttribute(attr) or 0) > tier then
                        self.toolsBought = (self.toolsBought or 0) + 1
                        self.toolNextAt = os.clock() + 0.3
                    else
                        self.toolsRefused = (self.toolsRefused or 0) + 1
                        self.toolNextAt = os.clock() + 2
                    end
                    self.toolBusy = false
                end)
                return
            end
        end
    end
end

function Nuker.bestTool(self, def, st)
    self:noteNeed(def, st)
    local bestSlot, bestRel = Inv.sel, Items.relHardness(Inv.held(), def, st.onGround, st.effects) or 0
    if not self.settings.autoTool then
        return bestSlot, bestRel
    end
    for i = 1, 9 do
        local slot = Inv.slots[i]
        if slot and slot.key then
            local rel = Items.relHardness(slot, def, st.onGround, st.effects) or 0
            if rel > bestRel + 1e-6 then
                bestSlot, bestRel = i, rel
            end
        end
    end
    local handRel = Items.relHardness(nil, def, st.onGround, st.effects) or 0
    local held = Inv.slots[bestSlot]
    if bestRel < handRel - 1e-6 and held and held.key then
        for i = 1, 9 do
            local slot = Inv.slots[i]
            if not (slot and slot.key) then
                return i, handRel
            end
        end
    end
    return bestSlot, bestRel
end

function Nuker.rayCells(self, ox, oy, oz, tx, ty, tz, devBuild, st, limit)
    local dx, dy, dz = tx - ox, ty - oy, tz - oz
    local len = sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1e-6 then
        return nil
    end
    dx, dy, dz = dx / len, dy / len, dz / len
    local x, y, z = floor(ox), floor(oy), floor(oz)
    local function axis(o, d, c)
        if d > 0 then
            return 1, (c + 1 - o) / d, 1 / d
        elseif d < 0 then
            return -1, (o - c) / -d, 1 / -d
        end
        return 0, huge, huge
    end
    local sx, tmx, tdx = axis(ox, dx, x)
    local sy, tmy, tdy = axis(oy, dy, y)
    local sz, tmz, tdz = axis(oz, dz, z)
    local list, cost = {}, 0
    for _ = 1, 96 do
        local t
        if tmx < tmy and tmx < tmz then
            t, x, tmx = tmx, x + sx, tmx + tdx
        elseif tmy < tmz then
            t, y, tmy = tmy, y + sy, tmy + tdy
        else
            t, z, tmz = tmz, z + sz, tmz + tdz
        end
        if t > len + 1e-3 then
            return nil
        end
        local id = World:get(x, y, z)
        if id == nil then
            return nil
        end
        local def = World.blocks[id]
        if def and def.bed then
            return {
                cost = cost,
                blocks = #list,
                first = list[1],
                list = list,
                bed = { x = x, y = y, z = z, def = def, bed = true },
            }
        end
        if def and def.solid then
            if not (devBuild or World:isPlaced(x, y, z)) then
                return nil
            end
            local d = dist3(ox, oy, oz, x + 0.5, y + 0.5, z + 0.5)
            if d > limit then
                return nil
            end
            local _, rel = self:bestTool(def, st)
            if not rel or rel <= 0 then
                return nil
            end
            cost = cost + math.ceil(1 / rel) + Build.HIT_DELAY
            list[#list + 1] = { x = x, y = y, z = z, def = def, bed = false, d = d }
        end
    end
    return nil
end

function Nuker.rayPlan(self, cells)
    local px, py, pz, st = localPos()
    local ex, ey, ez = px, py + Physics.EYE, pz
    local devBuild = LocalPlayer:GetAttribute("DevBuild") == true
    local limit = self:maxReach()
    local best
    for _, bed in ipairs(cells) do
        if bed.bed then
            local bx, by, bz = bed.x, bed.y, bed.z
            local pts = {
                { bx + 0.5, by + 0.3, bz + 0.5 },
                { bx + 0.5, by + 0.52, bz + 0.5 },
                { bx + 0.04, by + 0.3, bz + 0.5 },
                { bx + 0.96, by + 0.3, bz + 0.5 },
                { bx + 0.5, by + 0.3, bz + 0.04 },
                { bx + 0.5, by + 0.3, bz + 0.96 },
                { bx + 0.15, by + 0.45, bz + 0.15 },
                { bx + 0.85, by + 0.45, bz + 0.15 },
                { bx + 0.15, by + 0.45, bz + 0.85 },
                { bx + 0.85, by + 0.45, bz + 0.85 },
            }
            for _, p in ipairs(pts) do
                local plan = self:rayCells(ex, ey, ez, p[1], p[2], p[3], devBuild, st, limit)
                if plan and (not best or plan.cost < best.cost) then
                    plan.aim = p
                    best = plan
                end
            end
        end
    end
    return best
end

function Nuker.standable(self, x, y, z)
    local hw, h = Physics.HALF_W, Physics.HEIGHT
    local ground = false
    for cx = floor(x - hw), floor(x + hw) do
        for cz = floor(z - hw), floor(z + hw) do
            for cy = floor(y), floor(y + h - 0.01) do
                local def = World.blocks[World:get(cx, cy, cz) or -1]
                if def == nil or def.solid then
                    return false
                end
            end
            local under = World.blocks[World:get(cx, floor(y) - 1, cz) or -1]
            if under and under.solid then
                ground = true
            end
        end
    end
    return ground
end

Nuker.PEEK_PTS = {
    { 0.5, 0.3, 0.5 }, { 0.5, 0.52, 0.5 }, { 0.04, 0.3, 0.5 }, { 0.96, 0.3, 0.5 },
    { 0.5, 0.3, 0.04 }, { 0.5, 0.3, 0.96 },
}

function Nuker.peekPlan(self, cells, st)
    local R = floor(clamp(self.settings.peekReach, 0, 6))
    local devBuild = LocalPlayer:GetAttribute("DevBuild") == true
    local limit = self:maxReach()
    local baseY = floor(st.y + 0.001)
    local best
    for dy = -1, 2 do
        for dx = -R, R do
            for dz = -R, R do
                if dx * dx + dz * dz <= R * R then
                    local x, y, z = st.x + dx, baseY + dy, st.z + dz
                    local here = dx == 0 and dz == 0 and dy == 0
                    if here or self:standable(x, y, z) then
                        if here then
                            y = st.y
                        end
                        local ex, ey, ez = x, y + Physics.EYE, z
                        local off = sqrt(dx * dx + (y - st.y) ^ 2 + dz * dz)
                        for _, bed in ipairs(cells) do
                            if bed.bed then
                                for _, o in ipairs(Nuker.PEEK_PTS) do
                                    local tx, ty, tz = bed.x + o[1], bed.y + o[2], bed.z + o[3]
                                    if dist3(ex, ey, ez, tx, ty, tz) <= limit then
                                        local plan = self:rayCells(ex, ey, ez, tx, ty, tz, devBuild, st, limit)
                                        if plan then
                                            local score = plan.cost + off * 3
                                            if not best or score < best.score then
                                                plan.score = score
                                                plan.aim = { tx, ty, tz }
                                                plan.spot = { x = x, y = y, z = z }
                                                best = plan
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

function Nuker.peekGet(self, cells, st)
    local c = self.peekCache
    if c and self.peekTick - c.at < 8 then
        local f = c.plan and c.plan.first
        if not f or World:get(f.x, f.y, f.z) ~= Blocks.AIR then
            return c.plan
        end
    end
    local plan = self:peekPlan(cells, st)
    self.peekCache = { at = self.peekTick, plan = plan }
    return plan
end

function Nuker.phaseReady(self, spot)
    local b = hookState.moveBudget
    if not (spot and b.sx) then
        self.readyN, self.readySn = 0, nil
        return false
    end
    local inCell = abs(b.sx - spot.x) < 0.3 and abs(b.sz - spot.z) < 0.3 and abs(b.sy - spot.y) < 0.12
    if not inCell then
        self.readyN, self.readySn = 0, nil
        return false
    end
    if self.readySn ~= b.sn then
        self.readySn = b.sn
        self.readyN = (self.readyN or 0) + 1
    end
    return self.readyN >= 2
end

function Nuker.clearFrom(self, ex, ey, ez, bed, st)
    local c = self.clearCache
    local now = os.clock()
    if c and c.x == bed.x and c.y == bed.y and c.z == bed.z and now - c.at < 0.25
        and abs(c.ex - ex) + abs(c.ey - ey) + abs(c.ez - ez) < 0.2 then
        return c.clear
    end
    local devBuild = LocalPlayer:GetAttribute("DevBuild") == true
    local clear = false
    for _, cell in ipairs(self:bedCells(bed)) do
        for _, o in ipairs(Nuker.PEEK_PTS) do
            local plan = self:rayCells(ex, ey, ez, cell[1] + o[1], cell[2] + o[2], cell[3] + o[3], devBuild, st, 64)
            if plan and plan.blocks == 0 then
                clear = true
                break
            end
        end
        if clear then
            break
        end
    end
    self.clearCache = { x = bed.x, y = bed.y, z = bed.z, ex = ex, ey = ey, ez = ez, at = now, clear = clear }
    return clear
end

function Nuker.peekStep(self, spot, st)
    local R = clamp(self.settings.peekReach, 0, 6)
    local gx, gy, gz = 0, 0, 0
    if spot then
        gx, gy, gz = spot.x - st.x, spot.y - st.y, spot.z - st.z
        local cap = spot.phase and clamp(self.settings.bedReach, 1, 10) + 0.5 or R + 1.5
        if gx * gx + gz * gz > cap * cap or not spot.phase and not self:standable(spot.x, spot.y, spot.z) and (gx * gx + gz * gz) > 0.01 then
            self.peekSpot, self.peekCache = nil, nil
            spot = nil
            gx, gy, gz = 0, 0, 0
        end
    end
    if spot and spot.phase then
        local bx, by, bz = hookState.packetOffsetBase()
        gx, gy, gz = gx - bx, gy - by, gz - bz
    end
    local dx, dy, dz = gx - self.offX, gy - self.offY, gz - self.offZ
    local d = sqrt(dx * dx + dy * dy + dz * dz)
    if d < 0.02 then
        self.offX, self.offY, self.offZ = gx, gy, gz
        return spot ~= nil
    end
    local step = min(d, hookState.offsetAllowance())
    if step <= 0 then
        return false
    end
    self.offX, self.offY, self.offZ = self.offX + dx / d * step, self.offY + dy / d * step, self.offZ + dz / d * step
    hookState.spendOffset(step)
    return spot ~= nil and d - step < 0.02
end

Nuker.BED_FACES = { { 1, 0, 0 }, { -1, 0, 0 }, { 0, 0, 1 }, { 0, 0, -1 }, { 0, 1, 0 } }

function Nuker.bedCells(self, cell)
    local list = { { cell.x, cell.y, cell.z } }
    for _, d in ipairs(Nuker.BED_FACES) do
        local x, y, z = cell.x + d[1], cell.y + d[2], cell.z + d[3]
        local def = World.blocks[World:get(x, y, z) or -1]
        if def and def.bed then
            list[#list + 1] = { x, y, z }
        end
    end
    return list
end

function Nuker.maxReach(self)
    local r = min(self.settings.range, SERVER_DIG_RANGE)
    if self.settings.legit then
        r = min(r, Build.REACH)
    end
    return r
end

function Nuker.pickTarget(self, cells)
    local bed = cells[1]
    self.bedPhase = false
    if self.settings.preview then
        return bed, bed and (bed.bed and "bed" or "block") or nil
    end
    if self.settings.legit then
        self.peekSpot = nil
        if not (bed and bed.bed) then
            return bed, bed and "block" or nil
        end
        local plan = self:rayPlan(cells)
        self.plan = plan
        if not plan then
            return nil, "no line"
        end
        if plan.first then
            return plan.first, "legit " .. plan.blocks
        end
        return plan.bed, "bed"
    end
    if self.settings.bed and bed and bed.bed then
        local _, _, _, st = localPos()
        local ex, ey, ez = st.x, st.y + Physics.EYE, st.z
        local fx, fy, fz = bed.x + 0.5, bed.y + clamp(self.settings.bedEye, 0.6, 0.95) - Physics.EYE, bed.z + 0.5
        local reach = clamp(self.settings.bedReach, 1, 6)
        local eyeD = dist3(ex, ey, ez, bed.x + 0.5, bed.y + 0.3, bed.z + 0.5)
        if eyeD <= reach then
            self.plan = { bed = bed, aim = { bed.x + 0.5, bed.y + 0.3, bed.z + 0.5 }, blocks = 0, cost = 0 }
            self.peekSpot = { x = fx, y = fy, z = fz, phase = true }
            self.bedPhase = true
            return bed, "bed"
        end
        if not self:clearFrom(ex, ey, ez, bed, st) then
            return nil, "bed far"
        end
    end
    if self.settings.onlyBed then
        return bed, bed and (bed.bed and "bed" or "block") or nil
    end
    if self.settings.peek and bed and bed.bed then
        local _, _, _, st = localPos()
        local plan = self:peekGet(cells, st)
        self.plan = plan
        self.peekSpot = plan and plan.spot or nil
        if plan then
            if plan.first then
                return plan.first, "peek " .. plan.blocks
            end
            return plan.bed, "peek bed"
        end
    end
    if self.settings.parallel and not self.noParallel and bed and bed.bed then
        if self.batch then
            return self.batch.first, "spoof"
        end
        local plan = self:rayPlan(cells)
        self.plan = plan
        if plan and plan.blocks > 0 and plan.list then
            return plan.first, "spoof"
        end
    end
    if self.settings.rayClear and bed and bed.bed then
        local plan = self:rayPlan(cells)
        self.plan = plan
        if plan then
            if plan.first then
                return plan.first, "ray " .. plan.blocks
            end
            return plan.bed, "bed"
        end
    end
    if not (bed and bed.bed and self.settings.coverFallback) then
        return bed, bed and (bed.bed and "bed" or "block") or nil
    end
    local cover = self:coverFor(bed)
    if cover == nil then
        return bed, "bed"
    end
    if cover == false then
        return bed, "terrain?"
    end
    if cover.d > self:maxReach() then
        return bed, "bed"
    end
    return cover, "cover"
end

function Nuker.destroy(self, cell)
    local id = World:get(cell.x, cell.y, cell.z)
    local def = World.blocks[id]
    local preview = self.settings.preview
    if not preview then
        Inv.act("break", cell.x, cell.y, cell.z)
    end
    Sound.breakBlock(def, cell.x, cell.y, cell.z)
    Particles.blockBreak(cell.x, cell.y, cell.z, def)
    World:edit(cell.x, cell.y, cell.z, Blocks.AIR, false)
    WorldRender.update(cell.x, cell.y, cell.z)
    self.progress = nil
    self.cooldown = Build.HIT_DELAY
    if preview then
        self.previewBreaks = self.previewBreaks + 1
        hudDirty = true
        return
    end
    if cell.bed and self.bedPhase then
        local b = hookState.moveBudget
        local sp = self.peekSpot
        local log = self.phaseLog
        log[#log + 1] = string.format("%d,%d,%d sent %.2f,%.2f,%.2f spot %.2f,%.2f,%.2f n%d",
            cell.x, cell.y, cell.z, b.sx or 0, b.sy or 0, b.sz or 0, sp and sp.x or 0, sp and sp.y or 0, sp and sp.z or 0, self.readyN or 0)
        if #log > 12 then
            table.remove(log, 1)
        end
    end
    if cell.bed then
        local cellsBefore = {}
        for _, c in ipairs(self:bedCells(cell)) do
            local cid = World:get(c[1], c[2], c[3])
            if cid and cid ~= Blocks.AIR then
                cellsBefore[#cellsBefore + 1] = { c[1], c[2], c[3], cid }
            end
        end
        self.pendingConfirm = {
            x = cell.x, y = cell.y, z = cell.z, id = id, partners = cellsBefore,
            owner = bedOwnerOf(cell.x, cell.y, cell.z),
            ticks = self.settings.confirmTicks,
            phase = self.bedPhase,
        }
    end
end

function Nuker.confirm(self)
    local c = self.pendingConfirm
    if not c then
        return
    end
    c.ticks = c.ticks - 1
    local alive = bedAliveOnServer(c.owner)
    if alive == false then
        self:view(false)
        self.accepted = self.accepted + 1
        if c.phase then
            self.phaseOk = self.phaseOk + 1
        end
        self.pendingConfirm = nil
        hudDirty = true
        return
    end
    if c.ticks > 0 then
        return
    end
    self.pendingConfirm = nil
    if alive == true then
        self.rejects = self.rejects + 1
        if c.phase then
            self.phaseRejects = self.phaseRejects + 1
            local log = self.phaseLog
            if #log > 0 then
                log[#log] = log[#log] .. " REJECT"
            end
        end
        local k = cellKey(c.x, c.y, c.z)
        self.rejected[k] = (self.rejected[k] or 0) + 1
        if World:get(c.x, c.y, c.z) == Blocks.AIR then
            World:edit(c.x, c.y, c.z, c.id, true)
            WorldRender.update(c.x, c.y, c.z)
        end
        for _, pc in ipairs(c.partners or {}) do
            if World:get(pc[1], pc[2], pc[3]) == Blocks.AIR then
                World:edit(pc[1], pc[2], pc[3], pc[4], true)
                WorldRender.update(pc[1], pc[2], pc[3])
            end
        end
        hudDirty = true
    end
end

function Nuker.hit(self, cell, st)
    local held = Inv.held()
    local prog = self.progress
    if not prog or prog.x ~= cell.x or prog.y ~= cell.y or prog.z ~= cell.z then
        if not self.settings.preview then
            Inv.act("dig", cell.x, cell.y, cell.z)
        end
        local first = Items.relHardness(held, cell.def, st.onGround, st.effects) or 0
        local need = first > 0 and math.ceil(1 / first) or 1
        if first >= 1 and self.settings.breakSlack <= 0 and need <= 1 then
            self:destroy(cell)
            return
        end
        self.progress = { x = cell.x, y = cell.y, z = cell.z, dmg = 0, ticks = 0, over = 0, need = need }
        return
    end
    if prog.dmg < 1 then
        prog.dmg = f32(prog.dmg + (Items.relHardness(held, cell.def, st.onGround, st.effects) or 0))
    else
        prog.over = prog.over + 1
    end
    if prog.ticks % 4 == 0 then
        Sound.digBlock(cell.def, cell.x, cell.y, cell.z)
    end
    prog.ticks = prog.ticks + 1
    if prog.dmg >= 1 and prog.over >= self.settings.breakSlack and prog.ticks >= (prog.need or 1) + 1 then
        self:destroy(cell)
    end
end

function Nuker.batchTick(self, st)
    local b = self.batch
    if not b then
        local plan = self.plan
        if not (plan and plan.list and #plan.list > 0) then
            return
        end
        local slowest, slowRel
        for _, c in ipairs(plan.list) do
            local _, rel = self:bestTool(c.def, st)
            if not rel or rel <= 0 then
                return
            end
            if not slowRel or rel < slowRel then
                slowest, slowRel = c, rel
            end
        end
        if self.settings.autoTool then
            local slot = self:bestTool(slowest.def, st)
            if slot and slot ~= Inv.sel then
                if not self.restoreSlot then
                    self.restoreSlot = Inv.sel
                end
                pcall(Inv.select, slot)
                return
            end
        end
        local held = Inv.held()
        b = { cells = {}, t = 0, first = plan.first, aim = plan.aim }
        for _, c in ipairs(plan.list) do
            local rel = Items.relHardness(held, c.def, st.onGround, st.effects) or 0
            if rel <= 0 then
                return
            end
            b.cells[#b.cells + 1] = { x = c.x, y = c.y, z = c.z, def = c.def, need = math.ceil(1 / rel) + 1 + self.settings.breakSlack }
        end
        for _, c in ipairs(b.cells) do
            Inv.act("dig", c.x, c.y, c.z)
        end
        self.batch = b
        self.batches = (self.batches or 0) + 1
        return
    end
    if b.aim then
        local px, py, pz = localPos()
        local yaw, pitch = Aim.toward(px, py + Physics.EYE, pz, b.aim[1], b.aim[2], b.aim[3])
        Aim.request(yaw, pitch, 3)
    end
    b.t = b.t + 1
    local left = 0
    for _, c in ipairs(b.cells) do
        if not c.done then
            if b.t >= c.need then
                Inv.act("break", c.x, c.y, c.z)
                Sound.breakBlock(c.def, c.x, c.y, c.z)
                Particles.blockBreak(c.x, c.y, c.z, c.def)
                World:edit(c.x, c.y, c.z, Blocks.AIR, false)
                WorldRender.update(c.x, c.y, c.z)
                c.done = true
            else
                left = left + 1
            end
        end
    end
    if left == 0 then
        self.batch = nil
        self.batchCheck = { cells = b.cells, ticks = 12 }
        self.cooldown = Build.HIT_DELAY
    end
end

function Nuker.checkBatch(self)
    local c = self.batchCheck
    if not c then
        return
    end
    c.ticks = c.ticks - 1
    if c.ticks > 0 then
        return
    end
    self.batchCheck = nil
    local reverted = 0
    for _, cell in ipairs(c.cells) do
        if World:get(cell.x, cell.y, cell.z) ~= Blocks.AIR then
            reverted = reverted + 1
        end
    end
    self.batchReverts = (self.batchReverts or 0) + reverted
    if reverted > 0 and #c.cells > 1 then
        self.noParallel = true
        hudDirty = true
    end
end

function Nuker.onTick(self)
    self.peekTick = self.peekTick + 1
    self:toolTick()
    self:confirm()
    self:checkBatch()
    if LocalPlayer:GetAttribute("Dead") == true then
        self.offX, self.offY, self.offZ = 0, 0, 0
        self.peekSpot, self.peekCache = nil, nil
        self:view(false)
    end
    if self.cooldown > 0 then
        self.cooldown = self.cooldown - 1
        return
    end
    if self.pendingConfirm then
        return
    end
    if UIState.any() or LocalPlayer:GetAttribute("Dead") == true then
        return
    end
    local _, _, _, st = localPos()
    local cells = self:collect()
    if #cells == 0 then
        self:view(false)
        self.peekSpot, self.peekCache = nil, nil
        self:peekStep(nil, st)
        self.progress = nil
        self.plan = nil
        self.batch = nil
        if self.restoreSlot then
            if Inv.sel ~= self.restoreSlot then
                pcall(Inv.select, self.restoreSlot)
            end
            self.restoreSlot = nil
        end
        if self.digging then
            self.digging = nil
            hudDirty = true
        end
        return
    end

    local target, what = self:pickTarget(cells)
    local spot = what and (what:sub(1, 4) == "peek" or self.bedPhase) and self.peekSpot or nil
    local arrived = self:peekStep(spot, st)
    if spot and spot.phase then
        arrived = self:phaseReady(spot)
    end
    self:view(target ~= nil and cells[1].bed == true)
    if not target then
        self.progress = nil
        if what ~= self.digging then
            self.digging = what
            hudDirty = true
        end
        return
    end
    if spot and not arrived then
        if what ~= self.digging then
            self.digging = what
            hudDirty = true
        end
        self.shown = { x = target.x, y = target.y, z = target.z, bed = target.bed, at = os.clock() }
        return
    end
    local eyeX, eyeY, eyeZ
    if spot then
        eyeX, eyeY, eyeZ = spot.x, spot.y + Physics.EYE, spot.z
    else
        local lx, ly, lz = localPos()
        eyeX, eyeY, eyeZ = lx, ly + Physics.EYE, lz
    end
    if what == "spoof" and not self.settings.preview then
        if what ~= self.digging then
            self.digging = what
            hudDirty = true
        end
        self.shown = { x = target.x, y = target.y, z = target.z, bed = false, at = os.clock() }
        self:batchTick(st)
        if self.settings.swing then
            Controller.swing()
        end
        return
    end
    local prog = self.progress
    if prog and (prog.x ~= target.x or prog.y ~= target.y or prog.z ~= target.z) then
        local def = self:breakable(prog.x, prog.y, prog.z)
        if def and dist3(eyeX, eyeY, eyeZ, prog.x + 0.5, prog.y + 0.5, prog.z + 0.5) <= self:maxReach() then
            target = { x = prog.x, y = prog.y, z = prog.z, def = def, bed = def.bed ~= nil }
            what = target.bed and "bed" or "cover"
        end
    end
    if what ~= self.digging then
        self.digging = what
        hudDirty = true
    end
    self.shown = { x = target.x, y = target.y, z = target.z, bed = target.bed, at = os.clock() }
    if self.progress and (self.progress.x ~= target.x or self.progress.y ~= target.y or self.progress.z ~= target.z) then
        self.progress = nil
    end

    local fighting = self.settings.keepSword and KillAura.enabled and killauraTargetId ~= nil
    if self.settings.rotate and not self.settings.preview and not fighting then
        local key = cellKey(target.x, target.y, target.z)
        local sentLast = self.lastReq ~= nil and Aim.last == self.lastReq and self.aimKey == key
        local ax, ay, az = target.x + 0.5, target.y + 0.5, target.z + 0.5
        local plan = self.plan
        if target.bed and plan and plan.aim and plan.bed and plan.bed.x == target.x and plan.bed.y == target.y and plan.bed.z == target.z then
            ax, ay, az = plan.aim[1], plan.aim[2], plan.aim[3]
        elseif self.settings.legit and plan and plan.aim and plan.first and plan.first.x == target.x and plan.first.y == target.y and plan.first.z == target.z then
            ax, ay, az = plan.aim[1], plan.aim[2], plan.aim[3]
        end
        local yaw, pitch = Aim.toward(eyeX, eyeY, eyeZ, ax, ay, az)
        Aim.request(yaw, pitch, 3)
        local req = Aim.pending
        if not (req and req.priority == 3) then
            self.lastReq, self.aimKey = nil, nil
            return
        end
        self.lastReq, self.aimKey = req, key
        if not sentLast then
            self.waits = self.waits + 1
            return
        end
    end
    if fighting then
        if self.restoreSlot then
            if Inv.sel ~= self.restoreSlot then
                pcall(Inv.select, self.restoreSlot)
                self.progress = nil
            end
            self.restoreSlot = nil
        end
    elseif self.settings.autoTool and not self.settings.preview and target.def then
        local slot = self:bestTool(target.def, st)
        if slot and slot ~= Inv.sel and not self.progress then
            if not self.restoreSlot then
                self.restoreSlot = Inv.sel
            end
            pcall(Inv.select, slot)
        end
    end
    self:hit(target, st)
    if self.settings.swing then
        Controller.swing()
    end
end

function Scaffold.needed(self, st)
    local fy = self.lockedY or (floor(st.y) - 1)
    local x, z = st.x, st.z
    if isAir(floor(x), fy, floor(z)) then
        return true
    end
    local mx, mz = st.mx or 0, st.mz or 0
    if mx * mx + mz * mz < 0.0004 then
        return false
    end
    local hw = Physics.HALF_W
    for t = 1, self.settings.needTicks do
        local px, pz = x + mx * t, z + mz * t
        local cx, cz = floor(px), floor(pz)
        if isAir(cx, fy, cz) then
            local corners = 0
            for _, o in ipairs({ { -hw, -hw }, { hw, -hw }, { -hw, hw }, { hw, hw } }) do
                if isAir(floor(px + o[1]), fy, floor(pz + o[2])) then
                    corners = corners + 1
                end
            end
            if corners == 4 then
                return true
            end
        end
    end
    return false
end

function Scaffold.updateActive(self, st)
    if not self.settings.onlyWhenNeeded then
        self.active = true
        return true
    end
    if self:needed(st) then
        self.holdLeft = self.settings.holdTicks
    elseif self.holdLeft > 0 then
        self.holdLeft = self.holdLeft - 1
    end
    local was = self.active
    self.active = self.holdLeft > 0
    if was ~= self.active then
        hudDirty = true
    end
    return self.active
end

function Scaffold.editInput(self, input)
    if not self.active or UIState.any() or input.sneak then
        return
    end
    local held = Inv.held()
    local def = held and Items.defs[held.key]
    if not (def and def.block) then
        return
    end
    local moving = (input.forward or 0) ~= 0 or (input.strafe or 0) ~= 0
    if self.settings.sprint and (input.forward or 0) > 0 then
        input.sprintKey = true
    end
    if self.settings.autoJump and moving and Controller.state().onGround then
        input.jump = true
    end
end

hookState.inputProxy = {
    enabled = true,
    editInput = function(_, input)
        if Scaffold.enabled then
            Scaffold.editInput(Scaffold, input)
        end
        if KillAura.enabled and KillAura.wantJump then
            KillAura.critInput(KillAura, input)
        end
        local ab = hookState.autoBridgeMod
        if ab and ab.enabled then
            ab:editInput(input)
        end
    end,
}

local function installInputHook()
    hookState.scaffold = hookState.inputProxy
    if hookState.physicsHooked then
        return
    end
    local origTick = Physics.tick
    hookState.origPhysicsTick = origTick
    Physics.tick = function(state, world, input, ...)
        local sc = hookState.scaffold
        if sc and sc.enabled and type(input) == "table" and state == Controller.state() then
            local copy = table.clone(input)
            local ok = pcall(sc.editInput, sc, copy)
            if ok then
                input = copy
            end
        end
        return origTick(state, world, input, ...)
    end
    hookState.physicsHooked = true
end

---------------------------------------------------------------------------
-- module : SafeWalk + BedDefender + NoFall
---------------------------------------------------------------------------

do
    local SafeWalk = register({
        name = "SafeWalk",
        category = "Movement",
        settings = {
            whileScaffold = false,
        },
        tag = function(self)
            return "Edge"
        end,
    })

    local function installSafeWalkHook()
        hookState.safewalk = SafeWalk
        if hookState.safeWalkHooked then
            return
        end
        local inner = Physics.move
        Physics.move = function(state, ...)
            local sw = hookState.safewalk
            if sw and sw.enabled and state.onGround and not state.sneaking and state == Controller.state() then
                local sc = hookState.scaffold
                if sw.settings.whileScaffold or not (sc and sc.enabled and sc.active) then
                    state.sneaking = true
                    local r = table.pack(pcall(inner, state, ...))
                    state.sneaking = false
                    if not r[1] then
                        error(r[2], 0)
                    end
                    return table.unpack(r, 2, r.n)
                end
            end
            return inner(state, ...)
        end
        hookState.safeWalkHooked = true
    end

    function SafeWalk.onEnable(self)
        installSafeWalkHook()
    end

    local NoFall = register({
        name = "NoFall",
        category = "Movement",
        settings = {
            minFall = 1.2,
            mode = 5,
            autoSelect = true,
            chain = true,
            fallBudget = 1,
            holdCap = 9,
        },
        spoofed = 0,
        placed = 0,
        catches = 0,
        tag = function(self)
            local m = self.settings.mode
            if m == 5 then
                return "Spoof"
            end
            return m == 1 and "Ground" or (m == 2 and "Fly" or (m == 3 and "Both" or "Clutch"))
        end,
    })

    local function installFlagHook()
        if hookState.flagHooked then
            return true
        end
        if not (hookmetamethod and getnamecallmethod and newcclosure) then
            return false
        end
        local moveRemote = MoveRemote
        local original
        original = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
            if self ~= moveRemote then
                return original(self, ...)
            end
            local method = getnamecallmethod()
            if method == "FireServer" then
                local edit = hookState.flagEdit
                local buf = ...
                if edit and typeof(buf) == "buffer" and buffer.len(buf) >= 21 then
                    local f = buffer.readu8(buf, 20)
                    local ok, nf = pcall(edit, f)
                    if ok and type(nf) == "number" and nf ~= f then
                        buffer.writeu8(buf, 20, nf)
                    end
                end
            end
            if setnamecallmethod then
                setnamecallmethod(method)
            end
            return original(self, ...)
        end))
        hookState.flagHooked = true
        return true
    end

    hookState.flagEdit = function(f)
        if not (NoFall.enabled and alive) or NoFall.settings.mode >= 4 then
            return f
        end
        local st = Controller.state()
        if not st.onGround and (st.fallDistance or 0) >= NoFall.settings.minFall then
            NoFall.spoofed = NoFall.spoofed + 1
            local m = NoFall.settings.mode
            if m == 1 then
                return bit32.bor(f, 4)
            elseif m == 2 then
                return bit32.bor(f, 8)
            end
            return bit32.bor(f, 12)
        end
        return f
    end

    hookState.nofallMod = NoFall

    function NoFall.onEnable(self)
        self.restoreSlot = nil
        if not installFlagHook() then
            warn("[Brutality] executor has no namecall hook; NoFall flag modes inactive")
        end
    end

    function NoFall.onDisable(self)
        if self.restoreSlot and Inv.sel ~= self.restoreSlot then
            pcall(Inv.select, self.restoreSlot)
        end
        self.restoreSlot = nil
    end

    function NoFall.landing(self, st)
        local fx, fz = floor(st.x), floor(st.z)
        local fy = floor(st.y)
        for y = fy - 1, max(fy - 64, 0), -1 do
            if isSolid(fx, y, fz) then
                return y
            end
        end
        return nil
    end

    function NoFall.onTick(self)
        if self.settings.mode ~= 4 then
            return
        end
        if UIState.any() or LocalPlayer:GetAttribute("Dead") == true then
            return
        end
        local st = Controller.state()
        if st.onGround then
            if self.restoreSlot then
                if Inv.sel ~= self.restoreSlot then
                    pcall(Inv.select, self.restoreSlot)
                end
                self.restoreSlot = nil
            end
            return
        end
        local fall = st.fallDistance or 0
        if (st.my or 0) >= 0 or fall < self.settings.minFall then
            return
        end
        local ground = self:landing(st)
        if ground and fall + (st.y - (ground + 1)) <= 3 then
            return
        end
        local fx, fz = floor(st.x), floor(st.z)
        local fy = floor(st.y)
        local pick, bridge
        local cells = {}
        for y = fy - 1, fy - 3, -1 do
            if fall + (st.y - (y + 1)) <= 3 and isAir(fx, y, fz) then
                cells[#cells + 1] = y
            end
        end
        for _, y in ipairs(cells) do
            local sx, sy, sz, nx, ny, nz = Scaffold.supportFor(self, fx, y, fz)
            if sx then
                pick = { fx, y, fz, sx, sy, sz, nx, ny, nz }
                break
            end
        end
        if not pick and self.settings.chain then
            for _, y in ipairs(cells) do
                for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
                    local bx, bz = fx + d[1], fz + d[2]
                    if isAir(bx, y, bz) then
                        local sx, sy, sz, nx, ny, nz = Scaffold.supportFor(self, bx, y, bz)
                        if sx then
                            bridge = { bx, y, bz, sx, sy, sz, nx, ny, nz }
                            pick = { fx, y, fz, bx, y, bz, -d[1], 0, -d[2] }
                            break
                        end
                    end
                end
                if bridge then
                    break
                end
            end
        end
        if not pick then
            return
        end
        if not heldBlockItem() then
            if not self.settings.autoSelect then
                return
            end
            local slot = findBlockSlot()
            if not slot then
                return
            end
            if not self.restoreSlot then
                self.restoreSlot = Inv.sel
            end
            pcall(Inv.select, slot)
        end
        local held = Inv.held()
        local def = held and Items.defs[held.key]
        if not (def and def.block) then
            return
        end
        local eye = Controller.eye()
        if bridge then
            local x, y, z, sx, sy, sz, nx, ny, nz = table.unpack(bridge)
            local yaw, pitch = Aim.toward(eye.X, eye.Y, eye.Z, sx + 0.5 + nx * 0.5, sy + 0.5 + ny * 0.5, sz + 0.5 + nz * 0.5)
            Aim.request(yaw, pitch, 4)
            if not Scaffold.place(self, x, y, z, sx, sy, sz, nx, ny, nz, def) then
                return
            end
            self.bridges = (self.bridges or 0) + 1
        end
        local x, y, z, sx, sy, sz, nx, ny, nz = table.unpack(pick)
        local yaw, pitch = Aim.toward(eye.X, eye.Y, eye.Z, sx + 0.5 + nx * 0.5, sy + 0.5 + ny * 0.5, sz + 0.5 + nz * 0.5)
        Aim.request(yaw, pitch, 4)
        if Scaffold.place(self, x, y, z, sx, sy, sz, nx, ny, nz, def) then
            self.catches = self.catches + 1
        end
    end

    local BedDefender = register({
        name = "BedDefender",
        category = "World",
        settings = {
            layers = 1,
            reach = 4.5,
            placeDelay = 2,
            rotate = true,
            autoSelect = true,
        },
        placed = 0,
        delay = 0,
        left = 0,
        tag = function(self)
            return self.left > 0 and (self.left .. " left") or "Done"
        end,
    })

    local function cellOf(v)
        if type(v) ~= "table" then
            return nil
        end
        local x = v.x or v[1]
        local y = v.y or v[2]
        local z = v.z or v[3]
        if type(x) ~= "number" then
            return nil
        end
        return floor(x), floor(y), floor(z)
    end

    local function ownBed()
        local team = myTeam()
        local base = team ~= 0 and Map.bases and Map.bases[team]
        if not base then
            return nil
        end
        local hx, hy, hz = cellOf(base.bedHead)
        local fx, fy, fz = cellOf(base.bedFoot)
        if not hx or not fx then
            return nil
        end
        return { { hx, hy, hz }, { fx, fy, fz } }, team
    end

    local SIDES = { { 1, 0, 0 }, { -1, 0, 0 }, { 0, 0, 1 }, { 0, 0, -1 }, { 0, 1, 0 } }

    local function shell(bed, layers)
        local key = function(x, y, z)
            return x .. ":" .. y .. ":" .. z
        end
        local taken, out = {}, {}
        for _, c in ipairs(bed) do
            taken[key(c[1], c[2], c[3])] = true
        end
        local ring = bed
        local floorY = bed[1][2]
        for _ = 1, layers do
            local nextRing = {}
            local tops = {}
            for _, c in ipairs(ring) do
                for _, d in ipairs(SIDES) do
                    local x, y, z = c[1] + d[1], c[2] + d[2], c[3] + d[3]
                    local k = key(x, y, z)
                    if y >= floorY and not taken[k] then
                        taken[k] = true
                        local cell = { x, y, z }
                        if d[2] > 0 then
                            tops[#tops + 1] = cell
                        else
                            out[#out + 1] = cell
                        end
                        nextRing[#nextRing + 1] = cell
                    end
                end
            end
            for _, cell in ipairs(tops) do
                out[#out + 1] = cell
            end
            ring = nextRing
        end
        return out
    end

    function BedDefender.onEnable(self)
        self.delay = 0
        self.restoreSlot = nil
        self.aimKey = nil
        self.aimTicks = 0
    end

    function BedDefender.onDisable(self)
        if self.restoreSlot and Inv.sel ~= self.restoreSlot then
            pcall(Inv.select, self.restoreSlot)
        end
        self.restoreSlot = nil
        self.left = 0
    end

    function BedDefender.restore(self)
        if self.restoreSlot then
            if Inv.sel ~= self.restoreSlot then
                pcall(Inv.select, self.restoreSlot)
            end
            self.restoreSlot = nil
        end
    end

    function BedDefender.onTick(self)
        if self.delay > 0 then
            self.delay = self.delay - 1
        end
        if UIState.any() or LocalPlayer:GetAttribute("Dead") == true or not inGame() then
            self:restore()
            return
        end
        local bed, team = ownBed()
        if not bed or bedAliveOnServer(team) == false then
            self.left = 0
            self:restore()
            return
        end
        local s = self.settings
        local eye = Controller.eye()
        local ex, ey, ez = eye.X, eye.Y, eye.Z
        local best, bestD, left = nil, huge, 0
        for _, c in ipairs(shell(bed, clamp(floor(s.layers), 1, 3))) do
            local x, y, z = c[1], c[2], c[3]
            if isAir(x, y, z) then
                left = left + 1
                local d = dist3(ex, ey, ez, x + 0.5, y + 0.5, z + 0.5)
                if d <= s.reach and d < bestD then
                    local sx, sy, sz, nx, ny, nz = Scaffold.supportFor(self, x, y, z)
                    if sx then
                        best, bestD = { x, y, z, sx, sy, sz, nx, ny, nz }, d
                    end
                end
            end
        end
        if left ~= self.left then
            self.left = left
            hudDirty = true
        end
        if not best then
            self.aimKey = nil
            self:restore()
            return
        end

        if not heldBlockItem() then
            if not s.autoSelect then
                return
            end
            local slot = findBlockSlot()
            if not slot then
                return
            end
            if not self.restoreSlot then
                self.restoreSlot = Inv.sel
            end
            pcall(Inv.select, slot)
            return
        end

        local x, y, z, sx, sy, sz, nx, ny, nz = table.unpack(best)
        local k = x .. ":" .. y .. ":" .. z
        if s.rotate then
            local yaw, pitch = Aim.toward(ex, ey, ez, sx + 0.5 + nx * 0.5, sy + 0.5 + ny * 0.5, sz + 0.5 + nz * 0.5)
            Aim.request(yaw, pitch, 2)
            if self.aimKey ~= k then
                self.aimKey = k
                self.aimTicks = 0
                return
            end
            self.aimTicks = self.aimTicks + 1
        end
        if self.delay > 0 then
            return
        end
        local held = Inv.held()
        local def = held and Items.defs[held.key]
        if Scaffold.place(self, x, y, z, sx, sy, sz, nx, ny, nz, def) then
            self.delay = max(floor(s.placeDelay), 1)
            self.aimKey = nil
        end
    end
end

---------------------------------------------------------------------------
-- module : AntiVoid

do
    local AntiVoid = register({
        name = "AntiVoid",
        category = "Movement",
        settings = {
            drop = 4,
            maxBack = 48,
            cooldown = 10,
            hold = true,
            maxJump = 9,
        },
        safe = nil,
        saves = 0,
        wait = 0,
        held = 0,
        tag = function(self)
            return "Teleport | " .. self.saves
        end,
    })

    hookState.antiVoidMod = AntiVoid

    local function voidY()
        local v = tonumber(Map.VOID_Y)
        return v or 0
    end

    local function groundBelow(x, y, z)
        local fx, fz = floor(x), floor(z)
        local bottom = max(floor(voidY()), 0)
        for cy = floor(y) - 1, bottom, -1 do
            if isSolid(fx, cy, fz) then
                return cy
            end
        end
        return nil
    end

    local function teleportHandler()
        if hookState.tpHandler2 then
            return hookState.tpHandler2
        end
        if not (getconnections and getupvalues) then
            return nil
        end
        local ok, conns = pcall(getconnections, Remotes.Teleport.OnClientEvent)
        if not ok or type(conns) ~= "table" then
            return nil
        end
        local state = Controller.state()
        for _, c in ipairs(conns) do
            local fn = c.Function
            if type(fn) == "function" then
                local okU, ups = pcall(getupvalues, fn)
                if okU and type(ups) == "table" then
                    for _, v in pairs(ups) do
                        if v == state then
                            hookState.tpHandler2 = fn
                            return fn
                        end
                    end
                end
            end
        end
        return nil
    end

    function AntiVoid.teleport(self, x, y, z)
        local fn = teleportHandler()
        if fn and pcall(fn, x, y, z) then
            return true
        end
        local st = Controller.state()
        st.x, st.y, st.z = x, y, z
        st.mx, st.my, st.mz = 0, 0, 0
        st.fallDistance = 0
        return true
    end

    function AntiVoid.holdCheck(self)
        local st = Controller.state()
        local safe = self.safe
        local hold = self.settings.hold
            and safe
            and not st.onGround
            and self.wait <= 0
            and (st.my or 0) < 0
            and st.y < safe.y
            and (self.held or 0) < 60
            and LocalPlayer:GetAttribute("Dead") ~= true
            and dist3(st.x, st.y, st.z, safe.x, safe.y, safe.z) <= self.settings.maxBack
            and not groundBelow(st.x, st.y, st.z)
        local ff = hookState.fireballFlyMod
        if hold and ff and ff.enabled and (ff.boostLeft or 0) > 0 then
            hold = false
        end
        if hold then
            if (self.held or 0) == 0 then
                self.holdFrom = { x = st.x, y = st.y, z = st.z }
            end
            self.held = (self.held or 0) + 1
            self.spoofed = (self.spoofed or 0) + 1
            return true
        end
        if (self.held or 0) > 0 then
            self.releasedAt = os.clock()
        end
        self.held = 0
        return false
    end

    function AntiVoid.target(self, st, safe)
        local from = self.holdFrom
        if not from or (self.held or 0) == 0 then
            from = { x = st.x, y = st.y, z = st.z }
        end
        local lim = clamp(self.settings.maxJump, 2, 11)
        if sqrt((safe.x - from.x) ^ 2 + (safe.z - from.z) ^ 2) <= lim then
            return safe.x, safe.y, safe.z
        end
        local fly = hookState.flyCurrent
        if fly and fly.standNear then
            local ok, x, y, z = pcall(fly.standNear, fly, from.x, max(from.y, safe.y) + 0.5, from.z, lim)
            if ok and x then
                return x, y, z
            end
        end
        return nil
    end

    function AntiVoid.onEnable(self)
        self.safe = nil
        self.wait = 0
        self.held = 0
        hookState.antiVoidMod = self
        teleportHandler()
    end

    function AntiVoid.onDisable(self)
        self.held = 0
    end

    function AntiVoid.onTick(self)
        if LocalPlayer:GetAttribute("Dead") == true then
            self.safe = nil
            return
        end
        if self.wait > 0 then
            self.wait = self.wait - 1
        end
        local st = Controller.state()
        local bx, by, bz = floor(st.x), floor(st.y) - 1, floor(st.z)
        local onTop = isSolid(bx, by, bz) and st.y - (by + 1) < 0.05 and st.y - (by + 1) > -0.05
        if st.onGround or onTop then
            if isSolid(bx, by, bz) and isAir(bx, by + 1, bz) then
                self.safe = { x = bx + 0.5, y = by + 1, z = bz + 0.5 }
            end
            return
        end
        local safe = self.safe
        if not safe or self.wait > 0 or (st.my or 0) >= 0 then
            return
        end
        if groundBelow(st.x, st.y, st.z) then
            return
        end
        local below = safe.y - st.y
        if below < self.settings.drop and st.y > voidY() + 6 then
            return
        end
        if dist3(st.x, st.y, st.z, safe.x, safe.y, safe.z) > self.settings.maxBack then
            return
        end
        local ff = hookState.fireballFlyMod
        if ff and ff.enabled and (ff.boostLeft or 0) > 0 then
            return
        end
        local tx, ty, tz = self:target(st, safe)
        if not tx then
            self.farSkips = (self.farSkips or 0) + 1
            self.wait = max(floor(self.settings.cooldown), 1)
            return
        end
        if self:teleport(tx, ty, tz) then
            self.saves = self.saves + 1
            self.wait = max(floor(self.settings.cooldown), 1)
            hudDirty = true
        end
    end
end

---------------------------------------------------------------------------
-- module : Fly
---------------------------------------------------------------------------

do
    local Fly = register({
        name = "Fly",
        category = "Movement",
        settings = {
            mode = "Spoof",
            noDmg = true,
            fallCap = 1,
            fallHoldTicks = 40,
            fallHoldDist = 8,
            freeze = 3,
            boost = 1,
            decay = 0.977,
            floor = 0.5,
            boostTime = 0,
            maxGap = 3,
            onFlag = "Stop",
            dmgBoost = true,
            dmgSpeed = 1.5,
            useMove = true,
            dmgTime = 0.8,
            up = 0.3,
            down = 0.3,
            burst = 1,
            rest = 0,
            noFall = true,
            chase = true,
            chaseRange = 24,
            chaseOffset = 0,
            serverBox = false,
            spoof = 4,
            maxSpeed = 0.4,
            resyncGap = 4,
            resyncAfter = 1,
            hurtCam = true,
            governor = true,
            govRate = 0.5,
            govBurst = 11,
            groundTouch = true,
            touchAfter = 4,
            touchTicks = 4,
            touchDrop = 6,
            touchEarly = 1.5,
            edgeLook = 4,
            voidEgg = true,
            eggPitch = 45,
            eggRadius = 6,
            eggWait = 2.5,
            eggBuy = true,
            eggKeep = 2,
            landStop = true,
            landHold = true,
            landMaxJump = 11,
            landDrop = 40,
            landWait = 5,
            landStep = 0.5,
            landFast = 1,
            landRelease = 0,
        },
        setbacks = 0,
        phase = 0,
        alt = 0,
        tag = function(self)
            if self.landing then
                return string.format("landing %.1f", math.max(0, (self.holdY or 0) - (self.landing.y or 0)))
            end
            if self.settings.mode ~= "Hypixel" then
                return "Spoof"
            end
            if self.hyPhase == "freeze" then
                return string.format("Hypixel | wait %.1f", math.max(0, (self.hyUntil or 0) - os.clock()))
            end
            return string.format("Hypixel | %.2f", self.hySpeed or self.settings.boost)
        end,
    })
    Fly.choices = { mode = { "Spoof", "Hypixel", "Old" }, onFlag = { "Stop", "Ride" } }

    local function solidUnder(x, y, z)
        local id = World:get(floor(x), floor(y) - 1, floor(z))
        local d = id and World.blocks[id]
        return d and d.solid == true
    end

    local function installTickHook()
        if hookState.flyTickHooked2 then
            return
        end
        local orig = Physics.tick
        hookState.flyTickOrig = orig
        Physics.tick = function(st, ...)
            local res = orig(st, ...)
            local f = hookState.flyMod
            if f and f.enabled and f.holdY and st == Controller.state() then
                st.y = f.holdY
                st.my = 0
                st.onGround = false
                if f.settings.noFall then
                    st.fallDistance = 0
                    st.landedFrom = 0
                end
                f.alt = f.holdY
            end
            return res
        end
        hookState.flyTickHooked2 = true
    end

    hookState.flyTickFn = function(st, px, pz)
        local f = hookState.flyMod
        if not (f and f.enabled and f.holdY) or st ~= Controller.state() then
            return
        end
        if f.settings.mode == "Hypixel" then
            if f.hyPhase == "freeze" and f.fx then
                st.x, st.y, st.z = f.fx, f.fy, f.fz
                st.mx, st.my, st.mz = 0, 0, 0
                f.holdY = f.fy
                return
            end
            if f.hyPhase == "boost" then
                local input = hookState.physInput
                local world = hookState.physWorld
                local fw = type(input) == "table" and (input.forward or 0) or 0
                local sw = type(input) == "table" and (input.strafe or 0) or 0
                local r = math.rad(st.yaw or 0)
                local sn, cs = math.sin(r), math.cos(r)
                local dx, dz = sw * cs - fw * sn, fw * cs + sw * sn
                local d = sqrt(dx * dx + dz * dz)
                st.x, st.z = px, pz
                st.mx, st.mz = 0, 0
                if f.touchPhase == "ground" then
                    f:govern(0)
                    return
                end
                if f.touchPhase == "seek" or f.eggStage == "aim" then
                    f:seekStep(st, px, pz)
                    return
                end
                if not (d > 1e-4 and world) then
                    f:govern(0)
                end
                if d > 1e-4 and world then
                    local v = f.hySpeed or f.settings.boost
                    if f.settings.useMove then
                        local sp = hookState.speed3
                        local k = sp and clamp(sp.settings.factor, 1, 3) or 1
                        if sp and sp.settings.dmgBoost and hookState.kbAt
                            and os.clock() - hookState.kbAt <= clamp(sp.settings.dmgTime, 0.1, 3) then
                            k = math.max(k, clamp(sp.settings.dmgFactor, 1, 4))
                        end
                        v = Physics.speedAttr(st) * 2.16 * k
                        f.hySpeed = v
                    end
                    v = f:govern(v)
                    local n = math.max(1, math.ceil(v / 0.25))
                    local ux, uz = dx / d * v / n, dz / d * v / n
                    for _ = 1, n do
                        Physics.move(st, world, ux, 0, uz)
                    end
                end
                return
            end
        end
        if f.touchPhase == "ground" then
            st.x, st.z = px, pz
            st.mx, st.mz = 0, 0
            f:govern(0)
            return
        end
        if f.touchPhase == "seek" or f.eggStage == "aim" then
            f:seekStep(st, px, pz)
            return
        end
        local cap = f.settings.maxSpeed
        local dx, dz = st.x - px, st.z - pz
        local d = sqrt(dx * dx + dz * dz)
        if cap and cap > 0 and d > cap then
            local k = cap / d
            st.x, st.z = px + dx * k, pz + dz * k
            st.mx, st.mz = (st.mx or 0) * k, (st.mz or 0) * k
            f.capped = (f.capped or 0) + 1
            d = cap
        end
        local allowed = f:govern(d)
        if allowed < d - 1e-6 and d > 0 then
            local k = allowed / d
            st.x, st.z = px + (st.x - px) * k, pz + (st.z - pz) * k
            st.mx, st.mz = (st.mx or 0) * k, (st.mz or 0) * k
        end
    end

    hookState.flyCurrent = Fly

    function Fly.vertical(self, want)
        local s = self.settings
        if not s.governor then
            return want
        end
        local room = math.max(0, clamp(s.govBurst, 0, 20) - (self.bucket or 0))
        local v = math.min(want, room)
        self.bucket = (self.bucket or 0) + v
        return v
    end

    function Fly.govern(self, want)
        local s = self.settings
        if not s.governor then
            return want
        end
        local rate = clamp(s.govRate, 0.1, 1)
        local burst = clamp(s.govBurst, 0, 20)
        local used = self.bucket or 0
        local v = math.min(want, rate + math.max(0, burst - used))
        self.bucket = math.max(0, used + v - rate)
        if v < want - 1e-6 then
            self.governed = (self.governed or 0) + 1
        end
        return v
    end

    local function installCapHook()
        if hookState.flyCapHooked then
            return
        end
        local orig = Physics.tick
        Physics.tick = function(st, ...)
            local px, pz = st.x, st.z
            local res = orig(st, ...)
            local fn = hookState.flyTickFn
            if fn then
                pcall(fn, st, px, pz)
            end
            return res
        end
        hookState.flyCapHooked = true
    end

    function Fly.onEnable(self)
        self.accFall, self.sentFallY, self.fallHeld, self.holdFrom = 0, nil, 0, nil
        self.fallGaveUp, self.fallHeldPackets = 0, 0
        hookState.flyHoldPacket = nil
        if self.settings.hurtCam then
            pcall(hookState.animHurtOrig or Anim.hurt, Controller.anim())
        end
        self.setbacks = 0
        self.phase = 0
        self.holdY = Controller.state().y
        self.resyncs = 0
        self.airAt = os.clock()
        self.touchPhase = nil
        self.hyPhase, self.hySpeed, self.fx = nil, nil, nil
        if self.settings.mode == "Hypixel" then
            local st0 = Controller.state()
            self.fx, self.fy, self.fz = st0.x, st0.y, st0.z
            self.hyPhase = "freeze"
            self.hyUntil = os.clock() + clamp(self.settings.freeze, 0, 10)
        end
        if not hookState.flyTpConn2 then
            hookState.flyTpConn2 = Remotes.Teleport.OnClientEvent:Connect(function(x, y, z)
                local f = hookState.flyMod
                if f and f.enabled then
                    f.setbacks = f.setbacks + 1
                    f.bucket = clamp(f.settings.govBurst or 11, 0, 20)
                    if type(x) == "number" and type(y) == "number" and type(z) == "number" then
                        f.srvX, f.srvY, f.srvZ = x, y, z
                        f.srvAt = os.clock()
                        f.holdY = y
                    end
                    f.touchPhase = nil
                    hudDirty = true
                end
            end)
        end
        if not hookState.flySnapConn2 then
            hookState.flySnapConn2 = Remotes.Snapshot.OnClientEvent:Connect(function(b)
                local f = hookState.flyMod
                if not f or typeof(b) ~= "buffer" then
                    return
                end
                local id = LocalPlayer.UserId
                for i = 0, buffer.len(b) - 31, 31 do
                    if buffer.readf64(b, i) == id then
                        f.srvX = buffer.readf32(b, i + 8)
                        f.srvY = buffer.readf32(b, i + 12)
                        f.srvZ = buffer.readf32(b, i + 16)
                        f.srvFlags = buffer.readu8(b, i + 28)
                        f.srvAt = os.clock()
                        local mx, my, mz = f.srvX - (f.srvLastX or f.srvX), f.srvY - (f.srvLastY or f.srvY), f.srvZ - (f.srvLastZ or f.srvZ)
                        if not f.srvLastX or mx * mx + my * my + mz * mz > 0.0025 then
                            f.srvMovedAt = f.srvAt
                        end
                        f.srvLastX, f.srvLastY, f.srvLastZ = f.srvX, f.srvY, f.srvZ
                        return
                    end
                end
            end)
        end
        local prev = hookState.flyMod
        if prev and prev ~= self and prev.srvX and not self.srvX then
            self.srvX, self.srvY, self.srvZ, self.srvAt = prev.srvX, prev.srvY, prev.srvZ, prev.srvAt
        end
        hookState.flyMod = self
        self.srvMovedAt = os.clock()
        self.moveN, self.moveSent, self.moveDropped = 0, 0, 0
        installTickHook()
        installCapHook()
        installMoveHook()
    end

    local srvBox = makePool("flySrvBox", "Square", function(it)
        it.Thickness = 1
        it.Filled = false
        it.Color = Color3.fromRGB(255, 70, 70)
        it.Transparency = 1
    end)

    local srvText = makePool("flySrvText", "Text", function(it)
        it.Size = 13
        it.Center = true
        it.Outline = true
        it.Color = Color3.fromRGB(255, 70, 70)
    end)

    function Fly.groundBelow(self, x, fromY, z)
        local cx, cz = floor(x), floor(z)
        local start = floor(fromY - 0.001)
        for gy = start, start - clamp(self.settings.touchDrop, 1, 30), -1 do
            if isSolid(cx, gy, cz) then
                if isAir(cx, gy + 1, cz) and isAir(cx, gy + 2, cz) then
                    return gy + 1
                end
                return nil
            end
        end
        return nil
    end

    function Fly.touchTick(self, st, now)
        local s = self.settings
        if not s.groundTouch or self.hyPhase == "freeze" or not self.holdY then
            self.touchPhase = nil
            return
        end
        local hy = self.holdY
        if not self.touchPhase and hy - floor(hy) < 0.01 and solidUnder(st.x, hy, st.z) then
            self.airAt = now
        end
        self.airAt = self.airAt or now
        local phase = self.touchPhase
        if not phase then
            local air = now - self.airAt
            if air < clamp(s.touchAfter, 1, 5.4) then
                local early = air >= clamp(s.touchEarly, 0.5, 5)
                local dx, dz = self.lastDirX, self.lastDirZ
                if not (early and dx and self:groundBelow(st.x, hy, st.z)) then
                    return
                end
                local dl = sqrt(dx * dx + dz * dz)
                local look = clamp(s.edgeLook, 1, 10)
                if dl < 1e-4 or self:groundBelow(st.x + dx / dl * look, hy, st.z + dz / dl * look) then
                    return
                end
                self.edgeTouches = (self.edgeTouches or 0) + 1
            end
            local land = self:groundBelow(st.x, hy, st.z)
            if not land then
                local gx, gy, gz = self:standNear(st.x, hy, st.z, s.voidEgg and clamp(s.eggRadius, 2, 12) or 0)
                if gx then
                    self.touchGoal = { x = gx, y = gy, z = gz, at = now }
                    self.touchPhase, self.touchY, self.touchReturn, self.touchN = "seek", hy, hy, 0
                    return
                end
                if not self.noGroundAt or now - self.noGroundAt > 1 then
                    self.noGroundAt = now
                    self.touchMisses = (self.touchMisses or 0) + 1
                end
                if s.voidEgg then
                    self:eggThrow(st, now)
                end
                return
            end
            self.touchPhase, self.touchY, self.touchReturn, self.touchN = "drop", hy, hy, 0
            phase = "drop"
        end
        if phase == "seek" then
            local g = self.touchGoal
            if not g or now - g.at > 3 or not isSolid(floor(g.x), floor(g.y) - 1, floor(g.z)) then
                self.touchGoal = nil
                self.touchPhase = nil
                return
            end
            if (st.x - g.x) ^ 2 + (st.z - g.z) ^ 2 < 0.02 then
                self.touchGoal = nil
                self.touchPhase = "drop"
                phase = "drop"
            else
                return
            end
        end
        local y = self.touchY or hy
        if phase == "drop" then
            local land = self:groundBelow(st.x, y, st.z)
            if not land then
                self.touchPhase = "rise"
            else
                y = math.max(land, y - 0.5)
                if y <= land + 1e-6 then
                    y = land
                    self.touchPhase, self.touchN = "ground", 0
                end
            end
        elseif phase == "ground" then
            if solidUnder(st.x, y, st.z) then
                self.touchN = self.touchN + 1
            else
                self.touchPhase = "rise"
            end
            if self.touchN >= clamp(floor(s.touchTicks), 1, 20) then
                self.airAt = now
                self.touches = (self.touches or 0) + 1
                self.touchPhase = "rise"
            end
        elseif phase == "rise" then
            local ny = math.min(self.touchReturn or y, y + clamp(s.up, 0.05, 1))
            local cx, cz = floor(st.x), floor(st.z)
            if isAir(cx, floor(ny), cz) and isAir(cx, floor(ny + Physics.HEIGHT), cz) then
                y = ny
            else
                self.touchPhase = nil
            end
            if y >= (self.touchReturn or y) - 1e-6 then
                self.touchPhase = nil
            end
        end
        self.touchY = y
        self.holdY = y
    end

    function Fly.standNear(self, x, fromY, z, radius)
        if radius <= 0 then
            return nil
        end
        local cx, cz = floor(x), floor(z)
        local top = floor(fromY - 0.001)
        local bottom = top - clamp(self.settings.touchDrop, 1, 30)
        local best, bx, by, bz = huge, nil, nil, nil
        local r = floor(radius)
        for ox = -r, r do
            for oz = -r, r do
                local h = ox * ox + oz * oz
                if h <= radius * radius and h < best then
                    local tx, tz = cx + ox, cz + oz
                    for gy = top, bottom, -1 do
                        if isSolid(tx, gy, tz) then
                            if isAir(tx, gy + 1, tz) and isAir(tx, gy + 2, tz) then
                                local d = h + (top - gy) * 0.25
                                if d < best then
                                    best, bx, by, bz = d, tx + 0.5, gy + 1, tz + 0.5
                                end
                            end
                            break
                        end
                    end
                end
            end
        end
        return bx, by, bz
    end

    function Fly.seekStep(self, st, px, pz)
        st.x, st.z = px, pz
        st.mx, st.mz = 0, 0
        local g = self.touchPhase == "seek" and self.touchGoal
        if not g then
            self:govern(0)
            return
        end
        local dx, dz = g.x - px, g.z - pz
        local d = sqrt(dx * dx + dz * dz)
        local v = self:govern(math.min(d, 0.5))
        local world = hookState.physWorld
        if d < 1e-4 or v <= 0 then
            return
        end
        if world then
            local n = math.max(1, math.ceil(v / 0.25))
            local ux, uz = dx / d * v / n, dz / d * v / n
            for _ = 1, n do
                Physics.move(st, world, ux, 0, uz)
            end
            st.y = self.holdY or st.y
        else
            st.x, st.z = px + dx / d * v, pz + dz / d * v
        end
    end

    local function eggSlot()
        local best
        for i = 1, 36 do
            local sl = Inv.slots[i]
            if sl and sl.key == "bridge_egg" then
                if i <= 9 then
                    return i
                end
                best = best or i
            end
        end
        return best
    end

    function Fly.eggThrow(self, st, now)
        local s = self.settings
        if self.eggStage or now - (self.eggAt or 0) < clamp(s.eggWait, 0.5, 5) then
            return
        end
        local slot = eggSlot()
        if not slot then
            self.eggNone = (self.eggNone or 0) + 1
            return
        end
        if slot > 9 then
            local free
            for i = 9, 1, -1 do
                if not Inv.slots[i] then
                    free = i
                    break
                end
            end
            pcall(Inv.click, "swap", slot, free or 9)
            self.eggAt = now - clamp(s.eggWait, 0.5, 5) + 0.3
            return
        end
        local yaw = st.yaw or 0
        local fx, fz = self.lastDirX, self.lastDirZ
        if fx and (fx * fx + fz * fz) > 1e-4 then
            yaw = deg(atan2(-fx, fz))
        end
        self.eggStage, self.eggSlotN, self.eggYaw, self.eggStageAt = "aim", slot, yaw, now
    end

    function Fly.eggAimTick(self, now)
        if self.eggStage ~= "aim" then
            return
        end
        local pitch = clamp(self.settings.eggPitch, 0, 90)
        Aim.request(self.eggYaw or 0, pitch, 9)
        local p = Aim.pending
        if p and p.priority == 9 then
            p.egg = true
        end
        local last = Aim.last
        if last and last.egg then
            local slot = self.eggSlotN
            self.eggStage = nil
            self.eggAt = now
            self.eggThrows = (self.eggThrows or 0) + 1
            local prev = Inv.sel
            task.spawn(function()
                pcall(setthreadidentity, 2)
                if Inv.sel ~= slot then
                    pcall(Inv.select, slot)
                end
                local ok, seq = pcall(Inv.act, "launch", slot)
                if ok and seq then
                    pcall(Inv.predictTake, seq, slot, 1)
                end
                if prev and prev ~= slot then
                    pcall(Inv.select, prev)
                end
            end)
        elseif now - (self.eggStageAt or now) > 1 then
            self.eggStage = nil
            self.eggAt = now
            self.eggAimFails = (self.eggAimFails or 0) + 1
        end
    end

    function Fly.eggBuyTick(self, now)
        local s = self.settings
        if not (s.voidEgg and s.eggBuy) or self.eggBuyBusy or now < (self.eggBuyNext or 0) or not inGame() then
            return
        end
        self.eggBuyNext = now + 0.5
        local have = 0
        for i = 1, 45 do
            local sl = Inv.slots[i]
            if sl and sl.key == "bridge_egg" then
                have += sl.count or 1
            end
        end
        if have >= clamp(floor(s.eggKeep), 0, 16) then
            return
        end
        self.shopMod = self.shopMod or need(Shared, "Shop")
        local def = self.shopMod.ITEMS.bridge_egg
        if not def then
            return
        end
        if self.villagers == nil then
            local okV, V = pcall(require, ClientFolder:FindFirstChild("Villagers"))
            self.villagers = okV and V or false
        end
        if not self.villagers then
            return
        end
        local st = Controller.state()
        local near
        for _, e in ipairs(self.villagers.entities()) do
            if e.kind == "shop" and e.x and sqrt((e.x - st.x) ^ 2 + (e.z - st.z) ^ 2) <= 7 then
                near = true
                break
            end
        end
        if not near then
            return
        end
        local match = Subject.match
        local mode = (Teams.MODES[match and match:GetAttribute("Mode") or "solo"] or Teams.MODES.solo).prices
        local cur, amt = self.shopMod.price(def, mode)
        local money = 0
        for i = 1, 45 do
            local sl = Inv.slots[i]
            if sl and sl.key == cur then
                money += sl.count or 1
            end
        end
        if not amt or money < amt then
            self.eggBuyNext = now + 3
            return
        end
        self.eggBuyBusy = true
        task.spawn(function()
            pcall(setthreadidentity, 2)
            pcall(Inv.act, "buy", def.id)
            task.wait(1)
            self.eggsBought = (self.eggsBought or 0) + 1
            self.eggBuyBusy = false
        end)
    end

    function Fly.landFind(self, x, fromY, z)
        local cx, cz = floor(x), floor(z)
        local start = floor(fromY - 0.001)
        for gy = start, start - clamp(self.settings.landDrop, 1, 120), -1 do
            if isSolid(cx, gy, cz) then
                if isAir(cx, gy + 1, cz) and isAir(cx, gy + 2, cz) then
                    return gy + 1
                end
                return nil
            end
        end
        return nil
    end

    function Fly.beforeDisable(self)
        if self.landing then
            return false
        end
        local s = self.settings
        if not s.landStop or LocalPlayer:GetAttribute("Dead") == true then
            return false
        end
        local st = Controller.state()
        if st.onGround or not self.holdY then
            return false
        end
        local land = self:landFind(st.x, self.holdY, st.z)
        if not land then
            local gx, gy, gz = self:standNear(st.x, self.holdY, st.z, clamp(s.eggRadius, 2, 12))
            land = gy
            if gx then
                self.landSeek = { x = gx, z = gz }
            end
        end
        local release = clamp(s.landRelease, 0, 11)
        if not land or self.holdY - land <= release + 1 then
            self.landSeek = nil
            return false
        end
        self.landing = { y = land, at = os.clock(), hp = LocalPlayer:GetAttribute("Health") or 0, from = self.holdY }
        self.landSentY = self.holdY
        self.landHeld = 0
        self.landPackets = 0
        self.touchPhase, self.touchGoal = nil, nil
        self.hyPhase = nil
        hudDirty = true
        return true
    end

    function Fly.landFinish(self, why)
        local l = self.landing
        self.landing = nil
        self.landSeek = nil
        self.landHold = nil
        if l then
            self.lands = (self.lands or 0) + 1
            self.landWhy = why
            local before = l.hp
            task.delay(1.2, function()
                local after = LocalPlayer:GetAttribute("Health") or before
                local lost = before - after
                if lost > 0.05 then
                    self.landDmg = (self.landDmg or 0) + lost
                end
                self.landLast = { from = l.from, to = l.y, lost = lost, why = why, held = self.landHeld or 0, packets = self.landPackets or 0 }
            end)
        end
        setEnabled(self, false)
    end

    function Fly.landTick(self, st, now)
        local l = self.landing
        local s = self.settings
        if LocalPlayer:GetAttribute("Dead") == true then
            self:landFinish("dead")
            return
        end
        if now - l.at > clamp(s.landWait, 1, 20) then
            self:landFinish("timeout")
            return
        end
        local seek = self.landSeek
        local world = hookState.physWorld
        if seek and world then
            local dx, dz = seek.x - st.x, seek.z - st.z
            local d = sqrt(dx * dx + dz * dz)
            if d < 0.2 then
                self.landSeek = nil
            else
                local v = self:govern(math.min(d, 0.5))
                if v > 0 then
                    local n = math.max(1, math.ceil(v / 0.25))
                    local ux, uz = dx / d * v / n, dz / d * v / n
                    for _ = 1, n do
                        Physics.move(st, world, ux, 0, uz)
                    end
                end
                st.y = self.holdY or st.y
                st.mx, st.my, st.mz = 0, 0, 0
                st.fallDistance = 0
                return
            end
        elseif seek then
            self.landSeek = nil
        end
        self:govern(0)
        local y = self.holdY or st.y
        local land = self:landFind(st.x, y, st.z)
        if not land then
            self:landFinish("noground")
            return
        end
        l.y = land
        local release = clamp(s.landRelease, 0, 11)
        if y - land <= release + 0.01 then
            self:landFinish("release")
            return
        end
        local holding = s.landHold == true
        local step
        if holding then
            step = clamp(s.landFast, 0.1, 3)
        else
            step = self:vertical(clamp(s.landStep, 0.1, 1))
        end
        if step > 0 then
            self.holdY = math.max(land + release, y - step)
        end
        if holding then
            local jump = clamp(s.landMaxJump, 2, 30)
            if (self.landSentY or y) - (self.holdY or y) >= jump then
                self.landHold = nil
                self.landSentY = self.holdY
                self.landPackets = (self.landPackets or 0) + 1
            else
                self.landHold = true
            end
        end
        st.mx, st.my, st.mz = 0, 0, 0
        st.fallDistance = 0
        if (self.holdY or y) <= land + release + 0.01 then
            self:landFinish("ground")
        end
    end

    function Fly.onDisable(self)
        hookState.flyHoldPacket = nil
        self.accFall, self.fallHeld, self.holdFrom = 0, 0, nil
        if self.settings.noDmg and self.settings.mode ~= "Old" and self.holdY and not Controller.state().onGround then
            hookState.landHold, hookState.landHeldN, hookState.landFrom = true, 0, nil
        end
        self.landing = nil
        self.landSeek = nil
        self.touchPhase = nil
        self.touchGoal = nil
        self.eggStage = nil
        self.holdY = nil
        self.hyPhase, self.fx = nil, nil
        srvBox:finish()
        srvText:finish()
    end

    function Fly.onRender(self)
        if not self.enabled or not self.settings.serverBox or not self.srvY then
            srvBox:finish()
            srvText:finish()
            return
        end
        local hw = Physics.HALF_W
        local x, y, z = self.srvX, self.srvY, self.srvZ
        local me = Controller.state()
        if (x - me.x) ^ 2 + (y - me.y) ^ 2 + (z - me.z) ^ 2 < 2.25 then
            srvBox:finish()
            srvText:finish()
            return
        end
        local corners = {}
        for _, ox in ipairs({ -hw, hw }) do
            for _, oy in ipairs({ 0, Physics.HEIGHT }) do
                for _, oz in ipairs({ -hw, hw }) do
                    corners[#corners + 1] = { x + ox, y + oy, z + oz }
                end
            end
        end
        local bx, by, bw, bh = boxFromCorners(corners)
        if bx then
            local b = srvBox:get()
            b.Position = Vector2.new(bx, by)
            b.Size = Vector2.new(bw, bh)
            local st = Controller.state()
            local d = sqrt((x - st.x) ^ 2 + (y - st.y) ^ 2 + (z - st.z) ^ 2)
            local t = srvText:get()
            t.Position = Vector2.new(bx + bw * 0.5, by - 15)
            t.Text = string.format("SERVER  dy %+.2f  off %.1f  %.1fs ago", y - st.y, d, os.clock() - (self.srvAt or 0))
        end
        srvBox:finish()
        srvText:finish()
    end

    function Fly.fallTick(self, st)
        local s = self.settings
        if not s.noDmg or s.mode == "Old" then
            hookState.flyHoldPacket = nil
            self.accFall, self.fallHeld, self.holdFrom = 0, 0, nil
            return
        end
        local y = self.holdY or st.y
        local by = floor(y) - 1
        local onTop = isSolid(floor(st.x), by, floor(st.z))
            and y - (by + 1) < 0.05 and y - (by + 1) > -0.05
        self.onTopNow = (st.onGround or onTop) and true or nil
        if self.onTopNow then
            hookState.flyHoldPacket = nil
            self.fallHeld, self.holdFrom = 0, nil
            return
        end
        local add = (self.sentFallY or y) - y
        if add < 0 then
            add = 0
        end
        local acc = (self.accFall or 0) + add
        if acc <= clamp(s.fallCap or 2.5, 0.5, 2.9) then
            hookState.flyHoldPacket = nil
            self.accFall, self.sentFallY = acc, y
            return
        end
        self.fallHeld = (self.fallHeld or 0) + 1
        self.holdFrom = self.holdFrom or { st.x, y, st.z }
        local q = self.holdFrom
        local dx, dy, dz = st.x - q[1], y - q[2], st.z - q[3]
        if self.fallHeld <= clamp(s.fallHoldTicks or 40, 10, 200)
            and sqrt(dx * dx + dy * dy + dz * dz) <= clamp(s.fallHoldDist or 8, 2, 10) then
            hookState.flyHoldPacket = true
            return
        end
        hookState.flyHoldPacket = nil
        self.accFall, self.fallHeld, self.holdFrom = 0, 0, nil
        self.sentFallY = y
        self.fallGaveUp = (self.fallGaveUp or 0) + 1
    end

    function Fly.onTick(self)
        if LocalPlayer:GetAttribute("Dead") == true then
            self.holdY = nil
            hookState.flyHoldPacket = nil
            return
        end
        local st = Controller.state()
        if not self.holdY then
            self.holdY = st.y
        end
        local now = os.clock()
        self:fallTick(st)
        if self.landing then
            self:landTick(st, now)
            return
        end
        if self.settings.mode == "Hypixel" then
            self.srvMovedAt = now
        end
        if self.srvAt and self.srvMovedAt and now - self.srvAt < 0.5 and now - self.srvMovedAt > self.settings.resyncAfter then
            local gx, gy, gz = st.x - self.srvX, st.y - self.srvY, st.z - self.srvZ
            if gx * gx + gy * gy + gz * gz > self.settings.resyncGap ^ 2 then
                st.x, st.y, st.z = self.srvX, self.srvY, self.srvZ
                st.mx, st.my, st.mz = 0, 0, 0
                self.holdY = self.srvY
                self.srvMovedAt = now
                self.resyncs = (self.resyncs or 0) + 1
            end
        end
        if self.settings.mode == "Hypixel" then
            if self.hyPhase == "freeze" then
                hudDirty = true
                if now < (self.hyUntil or 0) then
                    return
                end
                if self.srvX and self.srvAt and now - self.srvAt < 0.5 then
                    local g = sqrt((st.x - self.srvX) ^ 2 + (st.y - self.srvY) ^ 2 + (st.z - self.srvZ) ^ 2)
                    if g > 0.5 then
                        st.x, st.y, st.z = self.srvX, self.srvY, self.srvZ
                        st.mx, st.my, st.mz = 0, 0, 0
                    end
                end
                self.hyPhase = "boost"
                self.hyHist = {}
                self.hyStart = now
                self.hySetbacks = self.setbacks
                self.hyResyncs = self.resyncs or 0
                self.hySpeed = clamp(self.settings.boost, 0.1, 3)
                self.holdY = st.y
            elseif self.hyPhase == "boost" then
                local limit = self.settings.boostTime
                local desync = false
                local hist = self.hyHist or {}
                self.hyHist = hist
                hist[#hist + 1] = { st.x, st.z }
                if #hist > 30 then
                    table.remove(hist, 1)
                end
                if self.srvX and self.srvAt and now - self.srvAt < 0.5 and now - (self.hyStart or now) > 0.5 then
                    local best = huge
                    for _, h in ipairs(hist) do
                        local g = (h[1] - self.srvX) ^ 2 + (h[2] - self.srvZ) ^ 2
                        if g < best then
                            best = g
                        end
                    end
                    desync = sqrt(best) > clamp(self.settings.maxGap, 1, 20)
                end
                if self.settings.onFlag == "Ride" and self.setbacks > (self.hySetbacks or 0) then
                    self.hySetbacks = self.setbacks
                    self.hyHist = {}
                    self.hyStart = now
                    self.hySpeed = clamp(self.settings.boost, 0.1, 3)
                    self.rides = (self.rides or 0) + 1
                end
                if desync and self.settings.onFlag == "Ride" then
                    st.x, st.y, st.z = self.srvX, self.srvY, self.srvZ
                    st.mx, st.my, st.mz = 0, 0, 0
                    st.fallDistance = 0
                    self.holdY = self.srvY
                    self.bucket = clamp(self.settings.govBurst or 11, 0, 20)
                    self.hyHist = {}
                    self.hyStart = now
                    self.desyncs = (self.desyncs or 0) + 1
                    self.rides = (self.rides or 0) + 1
                    desync = false
                end
                if desync or self.setbacks > (self.hySetbacks or 0)
                    or (limit > 0 and now - (self.hyStart or now) >= limit) then
                    if desync then
                        st.x, st.y, st.z = self.srvX, self.srvY, self.srvZ
                        st.mx, st.my, st.mz = 0, 0, 0
                        st.fallDistance = 0
                        self.desyncs = (self.desyncs or 0) + 1
                    end
                    self.hyPhase = nil
                    setEnabled(self, false)
                    return
                end
                local dec = clamp(self.settings.decay, 0.8, 1)
                local floorV = clamp(self.settings.floor, 0.1, 3)
                self.hySpeed = math.max(floorV, (self.hySpeed or self.settings.boost) * dec)
                if self.settings.dmgBoost and hookState.kbAt and hookState.kbAt >= (self.hyStart or now)
                    and now - hookState.kbAt <= clamp(self.settings.dmgTime, 0.1, 3) then
                    self.hySpeed = math.max(self.hySpeed, clamp(self.settings.dmgSpeed, 0.1, 3))
                    self.hySetbacks = self.setbacks
                    self.dmgBoosts = (self.dmgBoosts or 0) + 1
                end
            end
        end
        if UIState.any() then
            return
        end
        local up = UserInputService:IsKeyDown(Enum.KeyCode.Space)
        local down = UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
            or UserInputService:IsKeyDown(Enum.KeyCode.C)
        if up then
            local b, r = self.settings.burst, self.settings.rest
            self.phase = (self.phase + 1) % (b + r)
            if self.phase < b then
                self.holdY = self.holdY + self:vertical(self.settings.up)
            end
        elseif down then
            self.phase = 0
            if not solidUnder(st.x, self.holdY, st.z) then
                self.holdY = self.holdY - self:vertical(self.settings.down)
            end
        else
            self.phase = 0
        end
        self.chasing = false
        if not up and not down and self.settings.chase then
            local mine = myTeam()
            local best, bestD
            for _, rec in ipairs(Others.list()) do
                local p = rec.player
                local tt = p and (p:GetAttribute("Team") or 0) or 0
                local skip = rec.dead
                    or rec.villager
                    or (p and p:GetAttribute("Spectator") == true)
                    or (mine ~= 0 and tt == mine)
                if not skip then
                    local dx, dz = rec.x - st.x, rec.z - st.z
                    local d = sqrt(dx * dx + dz * dz)
                    if d <= self.settings.chaseRange and (not bestD or d < bestD) then
                        best, bestD = rec, d
                    end
                end
            end
            if best then
                self.chasing = true
                local dy = (best.y + self.settings.chaseOffset) - self.holdY
                local step = self.settings.down
                if dy > step then
                    dy = step
                elseif dy < -step then
                    dy = -step
                end
                self.holdY = self.holdY + dy
            end
        end
        if self.prevTX then
            local dx, dz = st.x - self.prevTX, st.z - self.prevTZ
            if dx * dx + dz * dz > 1e-4 then
                self.lastDirX, self.lastDirZ = dx, dz
            end
        end
        self.prevTX, self.prevTZ = st.x, st.z
        self:eggAimTick(now)
        pcall(self.eggBuyTick, self, now)
        self:touchTick(st, now)
        hudDirty = true
    end
end

---------------------------------------------------------------------------
-- module : RedPack
---------------------------------------------------------------------------

do
    local ItemModel = need(ClientFolder, "ItemModel")
    local RedPack = register({
        invLists = setmetatable({}, { __mode = "k" }),
        invSeen = setmetatable({}, { __mode = "k" }),
        name = "TexturePack",
        category = "Visual",
        settings = {
            armor = true,
            sword = true,
            allItems = true,
            color = Color3.fromRGB(255, 60, 60),
            invImage = "inventory",
            invAlpha = 0.45,
            invTint = true,
            slotAlpha = 0.45,
            sheen = true,
            sky = true,
        },
        tinted = setmetatable({}, { __mode = "k" }),
        armorOrig = setmetatable({}, { __mode = "k" }),
        tag = function(self)
            return "#" .. self.settings.color:ToHex():upper()
        end,
    })
    RedPack.colorDefaults = { color = Color3.fromRGB(255, 60, 60) }

    local DARK = Color3.fromRGB(46, 0, 0)
    local MID = Color3.fromRGB(176, 14, 14)
    local LIGHT = Color3.fromRGB(255, 112, 112)
    local ARMOR = Color3.fromRGB(255, 40, 40)

    function RedPack.shade(self, c)
        local l = 0.299 * c.R + 0.587 * c.G + 0.114 * c.B
        l = clamp(l * 1.25, 0, 1)
        if l < 0.5 then
            return DARK:Lerp(MID, l / 0.5)
        end
        return MID:Lerp(LIGHT, (l - 0.5) / 0.5)
    end

    function RedPack.wants(self, key)
        if type(key) ~= "string" then
            return false
        end
        if self.settings.allItems then
            return true
        end
        return self.settings.sword and string.find(key, "sword", 1, true) ~= nil
    end

    function RedPack.localBody(self)
        local b = self.body
        if b and b.armorTex then
            return b
        end
        for _, v in pairs(debug.getupvalues(Controller.start)) do
            if type(v) == "table" and v.armorTex then
                self.body = v
                return v
            end
        end
        return nil
    end

    function RedPack.isLocal(self, model, parent)
        local b = self:localBody()
        if b and b.item == model then
            return true
        end
        local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
        return typeof(parent) == "Instance" and pg ~= nil and parent:IsDescendantOf(pg)
    end

    function RedPack.paint(self, model)
        local boxes, parts = model.boxes, model.parts
        if not (boxes and parts) then
            return
        end
        for i, box in ipairs(boxes) do
            local part = parts[i]
            if part and not box.cube and typeof(box[7]) == "Color3" then
                part.Color = self:shade(box[7])
            end
        end
        self.tinted[model] = parts
    end

    function RedPack.unpaint(self, model)
        local boxes, parts = model.boxes, model.parts
        if boxes and parts then
            for i, box in ipairs(boxes) do
                local part = parts[i]
                if part and not box.cube and typeof(box[7]) == "Color3" then
                    part.Color = box[7]
                end
            end
        end
        self.tinted[model] = nil
    end

    function RedPack.onBuild(self, model, key, parent)
        if not (self.enabled and alive) then
            return
        end
        if self:wants(key) and self:isLocal(model, parent) then
            if self.tinted[model] ~= model.parts then
                self:paint(model)
            end
        elseif self.tinted[model] then
            self.tinted[model] = nil
        end
    end

    hookState.redpack = RedPack
    if not hookState.redHooked then
        local build, place = ItemModel.build, ItemModel.place
        ItemModel.build = function(model, key, parent, ...)
            local r = build(model, key, parent, ...)
            local rp = hookState.redpack
            if rp then
                pcall(rp.onBuild, rp, model, key, parent)
            end
            return r
        end
        ItemModel.place = function(model, ...)
            local r = place(model, ...)
            local rp = hookState.redpack
            if rp and rp.enabled and rp.tinted[model] and (model.glint or model.glinted) then
                pcall(rp.paint, rp, model)
            end
            return r
        end
        hookState.redHooked = true
    end

    function RedPack.applyArmor(self, b, t)
        local sheen = self.settings.sheen
        for i, e in ipairs(b.armorTex) do
            local tex = e[1]
            if self.armorOrig[e] == nil then
                self.armorOrig[e] = e[2]
            end
            e[2] = ARMOR
            local c = ARMOR
            if sheen then
                local w = 0.5 + 0.5 * math.sin(t * 2.4 - i * 0.35)
                c = ARMOR:Lerp(LIGHT, w * w * 0.55)
            end
            if typeof(tex) == "Instance" and tex.Parent then
                tex.Color3 = c
            end
        end
    end

    function RedPack.restoreArmor(self)
        for e, o in pairs(self.armorOrig) do
            e[2] = o
            if typeof(e[1]) == "Instance" and e[1].Parent then
                e[1].Color3 = o
            end
        end
        table.clear(self.armorOrig)
        table.clear(self.invLists)
    end

    if not hookState.redInv then
        hookState.redInv = setmetatable({}, { __mode = "k" })
    end
    if not hookState.redInvHooked then
        local newBody = Body.new
        Body.new = function(name, ...)
            local b = newBody(name, ...)
            if name == "InvBody" and type(b) == "table" then
                hookState.redInv[b] = true
            end
            return b
        end
        hookState.redInvHooked = true
    end

    if not hookState.redArmorHooked then
        local setArmor = Body.setArmor
        Body.setArmor = function(b, ...)
            local r = table.pack(setArmor(b, ...))
            local rp = hookState.redpack
            if rp and rp.enabled and rp.settings.armor and type(b) == "table" and b.armorTex and #b.armorTex > 0 then
                if hookState.redInv[b] or rp:localBody() == b then
                    pcall(rp.applyArmor, rp, b, os.clock())
                end
            end
            return table.unpack(r, 1, r.n)
        end
        hookState.redArmorHooked = true
    end

    if not hookState.redSlotHooked then
        local okC, Container = pcall(need, ClientFolder, "Container")
        if okC and type(Container) == "table" and type(Container.armorKey) == "function" then
            local armorKey = Container.armorKey
            Container.armorKey = function(who, slot, ...)
                local key, tint = armorKey(who, slot, ...)
                local rp = hookState.redpack
                if who == nil and key and rp and rp.enabled and rp.settings.armor then
                    tint = ARMOR
                end
                return key, tint
            end
            hookState.redSlotHooked = true
        end
    end

    local ICON_RED = Color3.fromRGB(255, 60, 60)
    local WHITE = Color3.new(1, 1, 1)
    if not hookState.redIcons then
        hookState.redIcons = setmetatable({}, { __mode = "k" })
    end
    hookState.redIconFn = function(label, key, r)
        local rp = hookState.redpack
        if typeof(label) ~= "Instance" then
            return
        end
        if rp and rp.enabled and r and rp:wants(key) then
            hookState.redIcons[label] = true
            label.ImageColor3 = ICON_RED
        elseif hookState.redIcons[label] then
            hookState.redIcons[label] = nil
            label.ImageColor3 = WHITE
        end
    end
    if not hookState.redIconHooked2 then
        local artModule = ClientFolder:FindFirstChild("Art", true)
        local okA, Art = pcall(function()
            return artModule and require(artModule)
        end)
        if okA and type(Art) == "table" and type(Art.icon) == "function" then
            local icon = Art.icon
            if not hookState.redIconOrig then
                hookState.redIconOrig = icon
            end
            Art.icon = function(label, key, ...)
                local r = icon(label, key, ...)
                local fn = hookState.redIconFn
                if fn then
                    pcall(fn, label, key, r)
                end
                return r
            end
            hookState.redIconHooked = true
            hookState.redIconHooked2 = true
        end
    end

    function RedPack.tintIcons(self)
        for label in pairs(hookState.redIcons) do
            if label.Parent == nil then
                hookState.redIcons[label] = nil
            elseif label.ImageColor3 ~= ICON_RED then
                label.ImageColor3 = ICON_RED
            end
        end
    end

    function RedPack.scanIcons(self)
        local orig = hookState.redIconOrig
        local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
        if not (orig and pg) then
            return
        end
        local probe = Instance.new("ImageLabel")
        local rects = {}
        for key in pairs(Items.defs) do
            if self:wants(key) and orig(probe, key) then
                rects[probe.Image .. "|" .. tostring(probe.ImageRectOffset)] = true
            end
        end
        probe:Destroy()
        for _, d in ipairs(pg:GetDescendants()) do
            if d:IsA("ImageLabel") and d.Image ~= "" and rects[d.Image .. "|" .. tostring(d.ImageRectOffset)] then
                hookState.redIcons[d] = true
                d.ImageColor3 = ICON_RED
            end
        end
    end

    function RedPack.clearIcons(self)
        for label in pairs(hookState.redIcons) do
            pcall(function()
                label.ImageColor3 = WHITE
            end)
            hookState.redIcons[label] = nil
        end
    end

    function RedPack.tintPreviews(self, t)
        for b in pairs(hookState.redInv) do
            local m = b.model
            if typeof(m) == "Instance" and m.Parent then
                if b.armorTex and #b.armorTex > 0 and (self.settings.sheen or self.invLists[b] ~= b.armorTex) then
                    self.invLists[b] = b.armorTex
                    self:applyArmor(b, t)
                end
            elseif os.clock() - (self.invSeen[b] or os.clock()) > 2 then
                hookState.redInv[b] = nil
                self.invLists[b] = nil
            end
            if typeof(m) == "Instance" and m.Parent then
                self.invSeen[b] = os.clock()
            elseif not self.invSeen[b] then
                self.invSeen[b] = os.clock()
            end
        end
    end

    local SKY_FACES = { "SkyboxUp", "SkyboxDn", "SkyboxLf", "SkyboxRt", "SkyboxFt", "SkyboxBk" }
    local SKY_FILES = {
        SkyboxUp = "isreal/redpack/up2.png",
        SkyboxDn = "isreal/redpack/dn.png",
        SkyboxLf = "isreal/redpack/side2.png",
        SkyboxRt = "isreal/redpack/side2.png",
        SkyboxFt = "isreal/redpack/side2.png",
        SkyboxBk = "isreal/redpack/side2.png",
    }

    RedPack.skyRamp = { 26, 27, 30, 33, 36, 40, 44, 49, 54, 59, 64, 69, 75, 81, 87, 93, 99, 106, 118, 138, 157, 176, 195, 213, 195, 178, 161, 144, 126, 109, 92, 75, 60 }

    function RedPack.crc(self, str)
        local t = self.crcTable
        if not t then
            t = {}
            for i = 0, 255 do
                local c = i
                for _ = 1, 8 do
                    if bit32.band(c, 1) == 1 then
                        c = bit32.bxor(0xEDB88320, bit32.rshift(c, 1))
                    else
                        c = bit32.rshift(c, 1)
                    end
                end
                t[i] = c
            end
            self.crcTable = t
        end
        local c = 0xFFFFFFFF
        for i = 1, #str do
            c = bit32.bxor(t[bit32.band(bit32.bxor(c, string.byte(str, i)), 255)], bit32.rshift(c, 8))
        end
        return bit32.bxor(c, 0xFFFFFFFF)
    end

    function RedPack.png(self, w, h, pixel)
        local rows = table.create(h)
        for y = 0, h - 1 do
            local row = table.create(w + 1)
            row[1] = "\0"
            for x = 0, w - 1 do
                local r, g, b = pixel(x, y)
                row[#row + 1] = string.char(r, g, b)
            end
            rows[y + 1] = table.concat(row)
        end
        local raw = table.concat(rows)
        local a, b = 1, 0
        for i = 1, #raw do
            a = (a + string.byte(raw, i)) % 65521
            b = (b + a) % 65521
        end
        local parts = { "\120\1" }
        local pos, n = 1, #raw
        repeat
            local len = math.min(65535, n - pos + 1)
            local final = pos + len > n and 1 or 0
            parts[#parts + 1] = string.char(final) .. string.pack("<I2I2", len, bit32.bxor(len, 0xFFFF)) .. raw:sub(pos, pos + len - 1)
            pos = pos + len
        until pos > n
        parts[#parts + 1] = string.pack(">I4", b * 65536 + a)
        local function chunk(kind, data)
            return string.pack(">I4", #data) .. kind .. data .. string.pack(">I4", self:crc(kind .. data))
        end
        return "\137PNG\r\n\26\n"
            .. chunk("IHDR", string.pack(">I4I4BBBBB", w, h, 8, 2, 0, 0, 0))
            .. chunk("IDAT", table.concat(parts))
            .. chunk("IEND", "")
    end

    function RedPack.skyFiles(self)
        if not (writefile and isfile) then
            return nil
        end
        local c = self.settings.color
        local hex = c:ToHex()
        local dir = "isreal/redpack/"
        local up, side, dn = dir .. "gen_" .. hex .. "_up.png", dir .. "gen_" .. hex .. "_side.png", dir .. "gen_" .. hex .. "_dn.png"
        if not (isfile(up) and isfile(side) and isfile(dn)) then
            local function tint(level)
                local k = level / 213
                return floor(clamp(c.R * k, 0, 1) * 255 + 0.5), floor(clamp(c.G * k, 0, 1) * 255 + 0.5), floor(clamp(c.B * k, 0, 1) * 255 + 0.5)
            end
            local ramp = self.skyRamp
            local ok = pcall(function()
                writefile(side, self:png(8, 128, function(_, y)
                    local f = y / 127 * (#ramp - 1)
                    local i = floor(f)
                    local lo, hi = ramp[i + 1], ramp[min(i + 2, #ramp)]
                    return tint(lo + (hi - lo) * (f - i))
                end))
                writefile(up, self:png(64, 64, function(x, y)
                    local dx, dy = (x - 31.5) / 32, (y - 31.5) / 32
                    return tint(14 + 12 * min(1, sqrt(dx * dx + dy * dy)))
                end))
                writefile(dn, self:png(8, 8, function()
                    return tint(60)
                end))
            end)
            if not ok then
                return nil
            end
        end
        return { SkyboxUp = up, SkyboxDn = dn, SkyboxLf = side, SkyboxRt = side, SkyboxFt = side, SkyboxBk = side }
    end

    function RedPack.skyAssets(self)
        if self.assets and self.assetsColor == self.settings.color then
            return self.assets
        end
        if not (getcustomasset and isfile) then
            return nil
        end
        self.assetsColor = self.settings.color
        local files = self:skyFiles() or SKY_FILES
        local out = {}
        for face, path in pairs(files) do
            if not isfile(path) then
                return nil
            end
            local ok, id = pcall(getcustomasset, path)
            if not ok or type(id) ~= "string" then
                return nil
            end
            out[face] = id
        end
        self.assets = out
        return out
    end

    function RedPack.applySky(self)
        local L = game:GetService("Lighting")
        local sky = L:FindFirstChildOfClass("Sky")
        local assets = self:skyAssets()
        if not (sky and assets) then
            return
        end
        if sky.SkyboxUp == assets.SkyboxUp then
            return
        end
        if not self.skyOrig or self.skyOrig.inst ~= sky then
            local o = { inst = sky, celestial = sky.CelestialBodiesShown, fog = L.FogColor }
            for _, f in ipairs(SKY_FACES) do
                o[f] = sky[f]
            end
            self.skyOrig = o
        end
        for _, f in ipairs(SKY_FACES) do
            sky[f] = assets[f]
        end
        sky.CelestialBodiesShown = false
        L.FogColor = MID:Lerp(Color3.new(0, 0, 0), 0.3)
    end

    function RedPack.restoreSky(self)
        local o = self.skyOrig
        if not o then
            return
        end
        self.skyOrig = nil
        local sky = o.inst
        if sky and sky.Parent then
            for _, f in ipairs(SKY_FACES) do
                sky[f] = o[f]
            end
            sky.CelestialBodiesShown = o.celestial
        end
        game:GetService("Lighting").FogColor = o.fog
    end

    function RedPack.loadInvImage(self)
        local name = self.settings.invImage
        self.invAsset, self.invLoaded = nil, name
        if type(name) ~= "string" or name == "" or not (isfile and getcustomasset) then
            return
        end
        name = name:gsub("/", ""):gsub(string.char(92), "")
        local path
        for _, ext in ipairs({ "", ".png", ".jpg", ".jpeg" }) do
            local p = "brutality/images/" .. name .. ext
            if (ext ~= "" or name:match("%.%w+$")) and isfile(p) then
                path = p
                break
            end
        end
        if not path then
            return
        end
        hookState.invSerial = (hookState.invSerial or 0) + 1
        local load = path
        if readfile and writefile then
            local ok, data = pcall(readfile, path)
            local copy = "brutality/_inv_" .. hookState.invSerial .. (path:match("%.%w+$") or ".png")
            if ok and type(data) == "string" and pcall(writefile, copy, data) then
                if self.invCopy and delfile and isfile(self.invCopy) then
                    pcall(delfile, self.invCopy)
                end
                self.invCopy, load = copy, copy
            end
        end
        local ok, id = pcall(getcustomasset, load)
        if ok and type(id) == "string" then
            self.invAsset = id
        end
    end

    function RedPack.invBackground(self, off)
        local pg = LocalPlayer:FindFirstChild("PlayerGui")
        local cg = pg and pg:FindFirstChild("Container")
        if not cg then
            return
        end
        if not off and self.invLoaded ~= self.settings.invImage then
            self:loadInvImage()
        end
        local want = not off and self.invAsset ~= nil and cg.Enabled and UIState.detail == "Inventory"
        for _, win in ipairs(cg:GetChildren()) do
            if win:IsA("Frame") then
                local bg = win:FindFirstChild("BrutalityInvBg")
                local panel = nil
                if want then
                    for _, c in ipairs(win:GetChildren()) do
                        if c:IsA("ImageLabel") and c.ZIndex == 0 and c.ScaleType == Enum.ScaleType.Slice then
                            panel = c
                            break
                        end
                    end
                end
                if panel then
                    if not bg then
                        bg = Instance.new("ImageLabel")
                        bg.Name = "BrutalityInvBg"
                        bg.BackgroundTransparency = 1
                        bg.BorderSizePixel = 0
                        bg.Position = UDim2.fromOffset(4, 4)
                        bg.Size = UDim2.new(1, -8, 1, -8)
                        bg.ScaleType = Enum.ScaleType.Crop
                        bg.ZIndex = 0
                        bg.Parent = win
                    end
                    bg.Image = self.invAsset
                    bg.ImageTransparency = clamp(self.settings.invAlpha, 0, 1)
                    bg.ImageColor3 = self.settings.invTint and ICON_RED or Color3.new(1, 1, 1)
                elseif bg then
                    bg:Destroy()
                end
                local alpha = panel and clamp(self.settings.slotAlpha, 0, 1) or 0
                for _, d in ipairs(win:GetChildren()) do
                    if d:IsA("ImageLabel") and d.Size == UDim2.fromOffset(18, 18) and d.ImageTransparency ~= alpha then
                        d.ImageTransparency = alpha
                    end
                end
            end
        end
    end

    function RedPack.recolor(self)
        local c = self.settings.color
        if typeof(c) ~= "Color3" or c == self.colorNow then
            return
        end
        self.colorNow = c
        local black, white = Color3.new(0, 0, 0), Color3.new(1, 1, 1)
        MID = c:Lerp(black, 0.3)
        DARK = c:Lerp(black, 0.82)
        LIGHT = c:Lerp(white, 0.45)
        ARMOR = c
        ICON_RED = c
        for model in pairs(self.tinted) do
            pcall(self.paint, self, model)
        end
        self.armorKey, self.armorList = nil, nil
        table.clear(self.invLists)
        if self.skyOrig then
            game:GetService("Lighting").FogColor = MID:Lerp(black, 0.3)
        end
    end

    function RedPack.onRender(self)
        self:recolor()
        local now = os.clock()
        if now - (self.invAt or 0) > 0.15 then
            self.invAt = now
            self:invBackground(false)
        end
        if self.settings.sky then
            self:applySky()
        elseif self.skyOrig then
            self:restoreSky()
        end
        if self.settings.armor then
            self:tintPreviews(os.clock())
        end
        if self.settings.sword or self.settings.allItems then
            self:tintIcons()
        elseif next(hookState.redIcons) then
            self:clearIcons()
        end
        local b = self:localBody()
        if not b then
            return
        end
        if self.settings.armor and b.armorTex and #b.armorTex > 0 then
            if self.settings.sheen or self.armorKey ~= b.armorKey or self.armorList ~= b.armorTex then
                self.armorKey, self.armorList = b.armorKey, b.armorTex
                self:applyArmor(b, os.clock())
            end
        elseif self.armorList then
            self:restoreArmor()
            self.armorKey, self.armorList = nil, nil
        end
        local item = b.item
        if item and item.parts and self:wants(item.key) and self.tinted[item] ~= item.parts then
            self:paint(item)
        end
    end

    function RedPack.onEnable(self)
        self.armorKey, self.armorList = nil, nil
        task.spawn(function()
            task.wait(0.5)
            pcall(self.scanIcons, self)
        end)
    end

    function RedPack.onDisable(self)
        self:invBackground(true)
        self:clearIcons()
        self:restoreSky()
        self:restoreArmor()
        self.armorKey, self.armorList = nil, nil
        for model in pairs(self.tinted) do
            pcall(self.unpaint, self, model)
        end
    end
end

---------------------------------------------------------------------------
-- module : Speed
---------------------------------------------------------------------------

local Speed = register({
    name = "Speed",
    category = "Movement",
    key = nil,
    settings = {
        mode = "Move",
        factor = 1.3,
        velocity = 0.4,
        brake = true,
        dmgBoost = true,
        dmgFactor = 2,
        dmgTime = 0.8,
        step = 0.2,
        spoof = 1,
        groundOnly = false,
        notWhileSneaking = true,
    },
    lagbacks = 0,
    tag = function(self)
        local s = self.settings
        local v = s.mode == "Velocity" and string.format("%.2f", s.velocity)
            or s.mode == "CFrame" and string.format("+%.2f", s.step)
            or string.format("%.2fx", s.factor)
        return string.format("%s %s | %d lag", s.mode, v, self.lagbacks)
    end,
})
Speed.choices = { mode = { "Move", "Velocity", "CFrame" } }

function Speed.applies(self, state, input)
    if state ~= Controller.state() then
        return false
    end
    if UIState.any() or LocalPlayer:GetAttribute("Dead") == true then
        return false
    end
    if self.settings.groundOnly and not state.onGround then
        return false
    end
    if type(input) == "table" then
        if self.settings.notWhileSneaking and input.sneak then
            return false
        end
        if (input.forward or 0) == 0 and (input.strafe or 0) == 0 then
            return false
        end
    end
    return state.fly ~= true and state.flying ~= true
end

local function installSpeedHook()
    hookState.speed = nil
    hookState.speed2 = nil
    hookState.speed3 = Speed
    hookState.kbFn = function(x, y, z, add)
        if type(x) ~= "number" or type(z) ~= "number" then
            return
        end
        if LocalPlayer:GetAttribute("Dead") == true then
            return
        end
        hookState.kbAt = os.clock()
        hookState.kbMag = sqrt(x * x + z * z)
        hookState.kbCount = (hookState.kbCount or 0) + 1
        local hjFn = hookState.highJumpKbFn
        if hjFn then
            pcall(hjFn, x, y, z, add)
        end
        local ffFn = hookState.fireballFlyKbFn
        if ffFn then
            pcall(ffFn, x, y, z, add)
        end
    end
    if not hookState.kbConn then
        hookState.kbConn = Remotes:WaitForChild("Velocity").OnClientEvent:Connect(function(...)
            local fn = hookState.kbFn
            if fn then
                pcall(fn, ...)
            end
        end)
    end
    local speedTickCore
    hookState.speedTickFn = function(innerTick, state, world, input, ...)
        local mag = hookState.midAirMod
        if not (hookState.midAirGhostOn and mag and mag.ghostSince and state == Controller.state()) then
            return speedTickCore(innerTick, state, world, input, ...)
        end
        local gy = mag.ghostY
        local px0, pz0 = state.x, state.z
        local wasGround = state.onGround
        local r = table.pack(speedTickCore(innerTick, state, world, input, ...))
        if mag.settings.safeWalk and not mag.settings.trail and gy and wasGround and (state.my or 0) <= 0
            and abs(state.y - (gy + 1)) < 0.1 then
            local hw = Physics.HALF_W
            local function held(x, z)
                for _, o in ipairs({ { -hw, -hw }, { hw, -hw }, { -hw, hw }, { hw, hw } }) do
                    local cx, cz = floor(x + o[1]), floor(z + o[2])
                    if mag.ghosts[cx .. "," .. gy .. "," .. cz] or isSolid(cx, gy, cz) then
                        return true
                    end
                end
                return false
            end
            if not held(state.x, state.z) then
                if held(state.x, pz0) then
                    state.z, state.mz = pz0, 0
                elseif held(px0, state.z) then
                    state.x, state.mx = px0, 0
                else
                    state.x, state.z, state.mx, state.mz = px0, pz0, 0, 0
                end
                state.y = gy + 1
                state.onGround = true
                mag.safeStops = (mag.safeStops or 0) + 1
            end
        end
        local a = mag.anchor
        if not a and mag.settings.desync == "Follow" and mag.fSent
            and (mag.fN or 0) >= clamp(floor(mag.settings.followCap or 22), 4, 24) then
            local fs = mag.fSent
            local dx, dz = state.x - fs[1], state.z - fs[3]
            local d = sqrt(dx * dx + dz * dz)
            if d > 8 then
                local k = 8 / d
                state.x, state.z = fs[1] + dx * k, fs[3] + dz * k
                state.mx, state.mz = 0, 0
                mag.ghostCapped = (mag.ghostCapped or 0) + 1
            end
        elseif a then
            local lim = clamp(mag.settings.maxRide or 17, 2, 17)
            local dx, dz = state.x - a[1], state.z - a[3]
            local d = sqrt(dx * dx + dz * dz)
            if d > lim then
                local k = lim / d
                state.x, state.z = a[1] + dx * k, a[3] + dz * k
                state.mx, state.mz = 0, 0
                mag.ghostCapped = (mag.ghostCapped or 0) + 1
            end
        end
        return table.unpack(r, 1, r.n)
    end
    speedTickCore = function(innerTick, state, world, input, ...)
        if state == Controller.state() then
            hookState.physWorld, hookState.physInput = world, input
        end
        local sp = Speed
        if not (alive and sp.enabled) then
            return innerTick(state, world, input, ...)
        end
        if sp.settings.mode == "Velocity" and sp.settings.brake and state == Controller.state()
            and type(input) == "table" and (input.forward or 0) == 0 and (input.strafe or 0) == 0
            and state.fly ~= true and state.flying ~= true then
            local r = table.pack(innerTick(state, world, input, ...))
            state.mx, state.mz = 0, 0
            return table.unpack(r, 1, r.n)
        end
        local ok, yes = pcall(sp.applies, sp, state, input)
        if not (ok and yes) then
            return innerTick(state, world, input, ...)
        end
        local mode = sp.settings.mode
        if mode == "Velocity" or mode == "CFrame" then
            local r = table.pack(innerTick(state, world, input, ...))
            if mode == "Velocity" then
                local fw = type(input) == "table" and (input.forward or 0) or 0
                local sw = type(input) == "table" and (input.strafe or 0) or 0
                local rr = math.rad(state.yaw or 0)
                local sn, cs = math.sin(rr), math.cos(rr)
                local dx, dz = sw * cs - fw * sn, fw * cs + sw * sn
                local m = sqrt(dx * dx + dz * dz)
                if m > 1e-4 then
                    local v = clamp(sp.settings.velocity, 0.05, 10)
                    state.mx, state.mz = dx / m * v, dz / m * v
                end
            else
                local fw = type(input) == "table" and (input.forward or 0) or 0
                local st = type(input) == "table" and (input.strafe or 0) or 0
                local r = math.rad(state.yaw or 0)
                local sn, cs = math.sin(r), math.cos(r)
                local dx, dz = st * cs - fw * sn, fw * cs + st * sn
                local d = sqrt(dx * dx + dz * dz)
                local stepLen = clamp(sp.settings.step, 0, 10)
                if d > 1e-4 and stepLen > 0 then
                    local n = math.max(1, math.ceil(stepLen / 0.25))
                    local ux, uz = dx / d * stepLen / n, dz / d * stepLen / n
                    for _ = 1, n do
                        Physics.move(state, world, ux, 0, uz)
                    end
                end
            end
            return table.unpack(r, 1, r.n)
        end
        local f = clamp(sp.settings.factor, 1, 3)
        if sp.settings.dmgBoost and hookState.kbAt
            and os.clock() - hookState.kbAt <= clamp(sp.settings.dmgTime, 0.1, 3) then
            f = math.max(f, clamp(sp.settings.dmgFactor, 1, 4))
            sp.dmgBoosts = (sp.dmgBoosts or 0) + 1
        end
        if f == 1 then
            return innerTick(state, world, input, ...)
        end
        hookState.speedState, hookState.speedF = state, f
        local r = table.pack(pcall(innerTick, state, world, input, ...))
        hookState.speedState, hookState.speedF = nil, nil
        if not r[1] then
            error(r[2], 0)
        end
        return table.unpack(r, 2, r.n)
    end
    if hookState.speedVersion == 2 then
        hookState.speedMoveHooked = true
    end
    if not hookState.speedMoveHooked then
        local innerMove = Physics.move
        Physics.move = function(state, world, dx, dy, dz, ...)
            local f = hookState.speedF
            if f and state == hookState.speedState and type(dx) == "number" and type(dz) == "number" then
                dx, dz = dx * f, dz * f
            end
            return innerMove(state, world, dx, dy, dz, ...)
        end
        hookState.speedMoveHooked = true
    end
    if not hookState.speedTickHooked3 then
        local innerTick = Physics.tick
        Physics.tick = function(state, world, input, ...)
            local fn = hookState.speedTickFn
            if fn then
                return fn(innerTick, state, world, input, ...)
            end
            return innerTick(state, world, input, ...)
        end
        hookState.speedTickHooked3 = true
    end
    hookState.speedVersion = 3
    if not hookState.speedLagConn3 then
        hookState.speedLagConn3 = Remotes:WaitForChild("Teleport").OnClientEvent:Connect(function()
            local sp = hookState.speed3
            if sp and sp.enabled then
                sp.lagbacks = sp.lagbacks + 1
            end
        end)
    end
end

---------------------------------------------------------------------------
-- module : AntiKnockback
---------------------------------------------------------------------------

local AntiKB = register({
    name = "AntiKnockback",
    category = "Combat",
    key = Enum.KeyCode.K,
    settings = {
        horizontal = 0,
        vertical = 0,
    },
    blocked = 0,
    tag = function(self)
        return string.format("%d%% %d%%", floor(self.settings.horizontal * 100 + 0.5), floor(self.settings.vertical * 100 + 0.5))
    end,
})

local function scaleVelocity(x, y, z, add)
    local mod = hookState.antikb
    if mod and mod.enabled and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        local h, v = mod.settings.horizontal, mod.settings.vertical
        local hj = hookState.highJumpMod
        if hj and hj.enabled and hj.settings.mode == "Velocity" and y > 0 then
            v = 1
        end
        mod.blocked = mod.blocked + 1
        if add then
            return x * h, y * v, z * h
        end
        local st = Controller.state()
        return st.mx + (x - st.mx) * h, st.my + (y - st.my) * v, st.mz + (z - st.mz) * h
    end
    return x, y, z
end

local function installVelocityHook()
    hookState.antikbBase = AntiKB
    hookState.antikb = setmetatable({}, {
        __index = function(_, k)
            if k == "settings" then
                local hj = hookState.highJumpMod
                local ff = hookState.fireballFlyMod
                local ride = ff and ff.enabled
                local raise = ride or (hj and hj.enabled and hj.settings.mode == "Velocity")
                return {
                    horizontal = ride and 1 or AntiKB.settings.horizontal,
                    vertical = raise and 1 or AntiKB.settings.vertical,
                }
            end
            return AntiKB[k]
        end,
        __newindex = function(_, k, v)
            AntiKB[k] = v
        end,
    })
    if hookState.velocityVersion == 2 then
        return true
    end
    if not (getconnections and hookfunction) then
        warn("[Brutality] executor lacks getconnections/hookfunction; AntiKnockback inactive")
        return false
    end
    local signal = Remotes:WaitForChild("Velocity").OnClientEvent
    if hookState.velocityConn then
        pcall(function() hookState.velocityConn:Disconnect() end)
        hookState.velocityConn = nil
    end
    local hooked = 0
    for _, conn in ipairs(getconnections(signal)) do
        local fn = conn.Function
        if fn then
            pcall(function() conn:Enable() end)
            local old
            old = hookfunction(fn, function(x, y, z, add, ...)
                x, y, z = scaleVelocity(x, y, z, add)
                return old(x, y, z, add, ...)
            end)
            hooked = hooked + 1
        end
    end
    if hooked == 0 then
        warn("[Brutality] no Velocity handler found")
        return false
    end
    hookState.velocityVersion = 2
    return true
end

---------------------------------------------------------------------------
-- module : SilentBow
---------------------------------------------------------------------------

do
    local Projectile = need(Shared, "Projectile")
    local ARROW = Projectile.KINDS.arrow
    local GRAV, DRAG = ARROW.gravity, ARROW.drag
    local LOSS = 1 - DRAG
    local LN_DRAG = math.log(DRAG)
    local MAX_TICKS = 160
    local SIDE = 0.16
    local MUZZLE_DY = -0.1

    local SilentBow = register({
        name = "SilentBow",
        category = "Combat",
        key = Enum.KeyCode.B,
        settings = {
            range = 70,
            fov = 180,
            minPower = 0.1,
            speed = 3,
            holdTicks = 2,
            lead = true,
            teammates = false,
            pathCheck = true,
            calibrate = true,
        },
        target = nil,
        solution = nil,
        hold = 0,
        drawing = false,
        lastCount = 0,
        releaseCount = 0,
        releasedAt = -1,
        shots = 0,
        measured = nil,
        lastShotSpeed = nil,
        originDy = nil,
        tag = function(self)
            local parts = {}
            local t = self.target
            if t then
                parts[#parts + 1] = t.player and t.player.Name or ("#" .. tostring(t.id))
            else
                parts[#parts + 1] = self.drawing and "no target" or "idle"
            end
            local sol = self.solution
            if sol then
                parts[#parts + 1] = string.format("%.0fm %.0f\u{B0} %.0ft", sol.dist, sol.pitch, sol.ticks)
            end
            if self.measured then
                parts[#parts + 1] = string.format("v%.2f", self.measured)
            end
            return table.concat(parts, " | ")
        end,
    })

    local function ticksFor(S)
        local k = 1 - S * LOSS
        if k <= 1e-6 then
            return nil
        end
        return math.log(k) / LN_DRAG
    end

    local function riseAnalytic(v, pitchDeg, dist)
        local r = rad(pitchDeg)
        local vh = v * math.cos(r)
        if vh < 1e-4 then
            return nil
        end
        local S = dist / vh
        local n = ticksFor(S)
        if not n or n > MAX_TICKS then
            return nil
        end
        return (-v * math.sin(r)) * S - (GRAV / LOSS) * (n - S)
    end

    local function riseExact(v, pitchDeg, dist)
        local r = rad(pitchDeg)
        local mh, my = v * math.cos(r), -v * math.sin(r)
        local h, y = 0, 0
        for i = 1, MAX_TICKS do
            local ph, py = h, y
            h = h + mh
            y = y + my
            mh = mh * DRAG
            my = my * DRAG - GRAV
            if h >= dist then
                local f = (dist - ph) / (h - ph)
                return py + (y - py) * f, i - 1 + f
            end
        end
        return nil
    end

    local function refine(v, dist, drop, a, b)
        local fa = riseExact(v, a, dist)
        if not fa then
            return nil
        end
        fa = fa - drop
        for _ = 1, 16 do
            local m = (a + b) * 0.5
            local rm = riseExact(v, m, dist)
            if not rm then
                b = m
            elseif (rm - drop <= 0) == (fa <= 0) then
                a, fa = m, rm - drop
            else
                b = m
            end
        end
        local pitch = (a + b) * 0.5
        local rise, ticks = riseExact(v, pitch, dist)
        if not rise then
            return nil
        end
        return pitch, ticks
    end

    local function solvePitch(v, dist, drop)
        local prevP, prevErr
        local brackets = {}
        local closest, closestErr
        for p = 80, -85, -1 do
            local rise = riseAnalytic(v, p, dist)
            if rise then
                local err = rise - drop
                if not closestErr or abs(err) < closestErr then
                    closest, closestErr = p, abs(err)
                end
                if prevErr and (prevErr <= 0) ~= (err <= 0) then
                    brackets[#brackets + 1] = { p, prevP }
                end
                prevP, prevErr = p, err
            else
                prevP, prevErr = nil, nil
            end
        end
        local arcs = {}
        for _, br in ipairs(brackets) do
            local pitch, ticks = refine(v, dist, drop, br[1], br[2])
            if pitch then
                arcs[#arcs + 1] = { pitch = pitch, ticks = ticks }
            end
        end
        return arcs, closest
    end

    local function pathClear(ox, oy, oz, yaw, pitch, v, ticks)
        local dx, dy, dz = Projectile.look(yaw, pitch)
        local len = sqrt(dx * dx + dy * dy + dz * dz)
        if len < 1e-9 then
            return false
        end
        local p = {
            kind = "arrow",
            ticksInAir = 0,
            age = 0,
            x = ox, y = oy, z = oz,
            mx = dx / len * v, my = dy / len * v, mz = dz / len * v,
        }
        local steps = min(floor(ticks), MAX_TICKS)
        for _ = 1, steps do
            local m = sqrt(p.mx * p.mx + p.my * p.my + p.mz * p.mz)
            if m > 1e-9 and World:raycast(p.x, p.y, p.z, p.mx, p.my, p.mz, m) then
                return false
            end
            Projectile.move(p)
        end
        return true
    end

    local function aimPoint(rec)
        return rec.x, rec.y + Physics.HEIGHT * 0.55, rec.z
    end

    function SilentBow.pick(self)
        local s = self.settings
        local mine = myTeam()
        local eye = Controller.eye()
        local ex, ey, ez = eye.X, eye.Y, eye.Z
        local st = Controller.state()
        local best, bestAng = nil, nil
        for _, rec in ipairs(Others.list()) do
            local player = rec.player
            local theirTeam = player and (player:GetAttribute("Team") or 0) or 0
            local friendly = mine ~= 0 and theirTeam == mine
            local skip = rec.dead
                or rec.villager
                or (player and player:GetAttribute("Spectator") == true)
                or (friendly and not s.teammates)
                or hookState.isBotRec(rec)
            if not skip then
                local ax, ay, az = aimPoint(rec)
                if dist3(ex, ey, ez, ax, ay, az) <= s.range then
                    local yaw, pitch = Aim.toward(ex, ey, ez, ax, ay, az)
                    local dyaw = abs((yaw - st.yaw + 180) % 360 - 180)
                    local dpitch = abs(pitch - st.pitch)
                    local ang = sqrt(dyaw * dyaw + dpitch * dpitch)
                    if ang <= s.fov and (not bestAng or ang < bestAng) then
                        best, bestAng = rec, ang
                    end
                end
            end
        end
        return best
    end

    function SilentBow.solve(self, target, v)
        local s = self.settings
        local eye = Controller.eye()
        local bx, by, bz = aimPoint(target)
        local vx = target.x - target.px
        local vy = target.y - target.py
        local vz = target.z - target.pz
        local oy = eye.Y + MUZZLE_DY
        local best
        for arcIndex = 1, 2 do
            local ox, oz = eye.X, eye.Z
            local yaw, pitch, ticks, dist, exact
            for _ = 1, 3 do
                local tx, ty, tz = bx, by, bz
                if s.lead and ticks then
                    tx, ty, tz = bx + vx * ticks, by + vy * ticks, bz + vz * ticks
                end
                local dx, dy, dz = tx - ox, ty - oy, tz - oz
                local flat = sqrt(dx * dx + dz * dz)
                if flat < 0.05 then
                    return { yaw = Controller.state().yaw, pitch = dy > 0 and -90 or 90, dist = flat, ticks = 0, exact = true }
                end
                yaw, dist = deg(atan2(-dx, dz)), flat
                local arcs, closest = solvePitch(v, flat, dy)
                local arc = arcs[arcIndex]
                if arc then
                    pitch, ticks, exact = arc.pitch, arc.ticks, true
                elseif arcIndex == 1 then
                    pitch, ticks, exact = closest or -40, nil, false
                else
                    pitch = nil
                    break
                end
                ox = eye.X - math.cos(rad(yaw)) * SIDE
                oz = eye.Z - math.sin(rad(yaw)) * SIDE
            end
            if not pitch then
                break
            end
            local sol = { yaw = yaw, pitch = clamp(pitch, -90, 90), dist = dist, ticks = ticks or 0, exact = exact }
            best = best or sol
            if not exact or not s.pathCheck or pathClear(ox, oy, oz, yaw, pitch, v, ticks) then
                return sol
            end
        end
        return best
    end

    function SilentBow.onTick(self)
        local s = self.settings
        local drawing = Controller.using == true and Controller.useAction == "bow"
        if drawing and not self.drawing then
            self.solution = nil
        elseif self.drawing and not drawing then
            self.releaseCount = self.lastCount
            self.releasedAt = os.clock()
            self.shots = self.shots + 1
            self.hold = floor(s.holdTicks)
            hudDirty = true
        end
        self.drawing = drawing

        if UIState.any() or not inGame() then
            self.target, self.solution, self.hold = nil, nil, 0
            return
        end

        if not drawing then
            if self.hold > 0 and self.solution then
                self.hold = self.hold - 1
                Aim.request(self.solution.yaw, self.solution.pitch, 3)
            else
                self.target, self.solution = nil, nil
            end
            return
        end

        self.lastCount = Controller.useCount or 0
        local power = Projectile.bowPower(self.lastCount + 1)
        if not power or power < s.minPower then
            self.target, self.solution = nil, nil
            return
        end

        local target = self:pick()
        self.target = target
        if not target then
            self.solution = nil
            return
        end

        local solution = self:solve(target, power * (self.measured or s.speed))
        self.solution = solution
        if solution then
            Aim.request(solution.yaw, solution.pitch, 3)
        end
    end

    function SilentBow.onEnable(self)
        if self.projConn then
            return
        end
        self.projConn = Remotes:WaitForChild("Proj").OnClientEvent:Connect(function(kind, _, what, x, y, z, mx, my, mz)
            if kind ~= "spawn" or what ~= "arrow" then
                return
            end
            if os.clock() - self.releasedAt > 0.4 then
                return
            end
            local eye = Controller.eye()
            if dist3(x, y, z, eye.X, eye.Y, eye.Z) > 2.5 then
                return
            end
            self.lastShotSpeed = sqrt(mx * mx + my * my + mz * mz)
            self.originDy = y - eye.Y
            if self.settings.calibrate and (Projectile.bowPower(self.releaseCount + 1) or 0) >= 1 then
                self.measured = self.lastShotSpeed
                hudDirty = true
            end
        end)
    end

    function SilentBow.onDisable(self)
        if self.projConn then
            self.projConn:Disconnect()
            self.projConn = nil
        end
        self.target, self.solution, self.hold = nil, nil, 0
    end
end

---------------------------------------------------------------------------
-- module : Trajectories
---------------------------------------------------------------------------

do
    local Projectile = need(Shared, "Projectile")
    local THROWN = { ender_pearl = true, bridge_egg = true, bedbug = true }
    local MAX_STEPS = 160

    local Trajectories = register({
        name = "Trajectories",
        category = "Visual",
        key = Enum.KeyCode.J,
        settings = {
            bowIdle = true,
            throwables = true,
            fireball = true,
            marker = true,
            thickness = 2,
            path = Color3.fromRGB(255, 255, 255),
            silent = Color3.fromRGB(255, 70, 70),
            hit = Color3.fromRGB(255, 215, 90),
        },
        hitName = nil,
        tag = function(self)
            return self.hitName or ""
        end,
    })

    local linePool = makePool("trajLine", "Line", function(d)
        d.Thickness = 2
        d.Transparency = 1
    end)
    local markPool = makePool("trajMark", "Circle", function(d)
        d.Thickness = 2
        d.NumSides = 20
        d.Filled = false
        d.Transparency = 1
    end)
    local textPool = makePool("trajText", "Text", function(d)
        d.Size = 15
        d.Center = true
        d.Outline = true
        d.Font = 2
    end)

    local COL_PATH = Color3.fromRGB(255, 255, 255)
    local COL_SILENT = Color3.fromRGB(255, 70, 70)
    local COL_HIT = Color3.fromRGB(255, 215, 90)

    local points, entities = {}, {}

    function Trajectories.source(self)
        local s = self.settings
        local held = Inv.held()
        local key = held and held.key
        if not key then
            return nil
        end
        local st = Controller.state()
        local yaw, pitch = st.yaw, st.pitch
        if key == "bow" then
            local drawing = Controller.using == true and Controller.useAction == "bow"
            if not drawing and not s.bowIdle then
                return nil
            end
            local bow = Modules.SilentBow
            local power = drawing and Projectile.bowPower((Controller.useCount or 0) + 1) or 1
            if not power then
                power = 0.1
            end
            local silent = false
            if drawing and bow and bow.enabled and bow.solution then
                yaw, pitch, silent = bow.solution.yaw, bow.solution.pitch, true
            end
            local speed = (bow and (bow.measured or bow.settings.speed)) or 3
            return "arrow", yaw, pitch, power * speed, silent
        end
        if THROWN[key] and s.throwables then
            return key, yaw, pitch, Projectile.THROW_SPEED, false
        end
        if key == "fireball" and s.fireball then
            return "fireball", yaw, pitch, 0, false
        end
        return nil
    end

    function Trajectories.simulate(self, kind, yaw, pitch, speed)
        local eye = Controller.eye()
        local p
        if kind == "fireball" then
            p = Projectile.fireball(eye.X, eye.Y - 0.1, eye.Z, yaw, pitch)
        else
            p = Projectile.launch(kind, eye.X, eye.Y, eye.Z, yaw, pitch, speed)
        end
        table.clear(entities)
        local mine = myTeam()
        for _, rec in ipairs(Others.list()) do
            if not rec.dead then
                entities[#entities + 1] = { rec.id, rec.x, rec.y, rec.z, rec = rec, mine = mine }
            end
        end
        local n = 1
        points[1] = p.x
        points[2] = p.y
        points[3] = p.z
        local hit, hitRec
        for _ = 1, MAX_STEPS do
            local res = Projectile.trace(p, World, entities)
            if res then
                if res.block then
                    n = n + 1
                    points[n * 3 - 2], points[n * 3 - 1], points[n * 3] = res.hx, res.hy, res.hz
                    hit = "block"
                else
                    for _, e in ipairs(entities) do
                        if e[1] == res.entity then
                            hitRec = e.rec
                            break
                        end
                    end
                    n = n + 1
                    local r = hitRec
                    if r then
                        points[n * 3 - 2], points[n * 3 - 1], points[n * 3] = r.x, r.y + Physics.HEIGHT * 0.55, r.z
                    else
                        points[n * 3 - 2], points[n * 3 - 1], points[n * 3] = p.x + p.mx, p.y + p.my, p.z + p.mz
                    end
                    hit = "entity"
                end
                break
            end
            Projectile.move(p)
            n = n + 1
            points[n * 3 - 2], points[n * 3 - 1], points[n * 3] = p.x, p.y, p.z
            if p.y < World.oy - 10 then
                break
            end
        end
        for i = #points, n * 3 + 1, -1 do
            points[i] = nil
        end
        return n, hit, hitRec
    end

    function Trajectories.onRender(self)
        local s = self.settings
        local kind, yaw, pitch, speed, silent
        if not UIState.any() and LocalPlayer:GetAttribute("Dead") ~= true then
            kind, yaw, pitch, speed, silent = self:source()
        end
        if not kind then
            self.hitName = nil
            linePool:finish()
            markPool:finish()
            textPool:finish()
            return
        end
        local n, hit, hitRec = self:simulate(kind, yaw, pitch, speed)
        local color = hitRec and self.settings.hit or (silent and self.settings.silent or self.settings.path)
        local thick = max(1, s.thickness)
        local px, py, pz
        for i = 1, n do
            local sx, sy, sz = toScreen(points[i * 3 - 2], points[i * 3 - 1], points[i * 3])
            if i > 1 and pz > 0 and sz > 0 then
                local line = linePool:get()
                line.From = Vector2.new(px, py)
                line.To = Vector2.new(sx, sy)
                line.Color = color
                line.Thickness = thick
                line.Transparency = 0.35 + 0.65 * (1 - (i - 1) / max(n, 2))
            end
            px, py, pz = sx, sy, sz
        end
        linePool:finish()

        self.hitName = hitRec and (hitRec.player and hitRec.player.Name or ("#" .. tostring(hitRec.id))) or nil
        if s.marker and hit and pz and pz > 0 then
            local ring = markPool:get()
            ring.Position = Vector2.new(px, py)
            ring.Radius = hitRec and 9 or 6
            ring.Color = color
            local inner = markPool:get()
            inner.Position = Vector2.new(px, py)
            inner.Radius = 2
            inner.Color = color
            if self.hitName then
                local label = textPool:get()
                label.Text = self.hitName
                label.Color = color
                label.Position = Vector2.new(px, py - 26)
            end
        end
        markPool:finish()
        textPool:finish()
    end

    function Trajectories.onDisable(self)
        self.hitName = nil
        linePool:finish()
        markPool:finish()
        textPool:finish()
    end
end

---------------------------------------------------------------------------
-- module : Cape
---------------------------------------------------------------------------

do
    local Cape = register({
        name = "Cape",
        category = "Visual",
        settings = {
            animate = true,
            fps = 12,
            glow = true,
            light = true,
            vfx = true,
            image = "",
            color = Color3.fromRGB(255, 30, 30),
        },
        frames = {},
        tag = function(self)
            if self.missing then
                return "not found"
            end
            if not self.image then
                return "no image"
            end
            if self.custom then
                return "Custom"
            end
            return #self.frames > 1 and "Animated" or "Default"
        end,
    })

    local FILES = { "isreal/cape.png", "isreal/cape.jpg", "isreal/cape_default.png" }
    local IMAGE_DIR = "brutality/images/"
    if makefolder and isfolder then
        pcall(function()
            if not isfolder("brutality") then
                makefolder("brutality")
            end
            if not isfolder("brutality/images") then
                makefolder("brutality/images")
            end
        end)
    end

    function Cape.imagePath(self)
        local name = self.settings.image
        if type(name) ~= "string" or name == "" or not isfile then
            return nil
        end
        name = name:gsub(string.char(92), "/"):gsub("/+$", "")
        if name:find("..", 1, true) then
            return nil
        end
        for _, base in ipairs({ IMAGE_DIR .. name, name }) do
            if isfolder and isfolder(base) then
                return nil, base
            end
            if base:match("%.%w+$") and isfile(base) then
                return base
            end
            for _, ext in ipairs({ ".png", ".jpg", ".jpeg" }) do
                if isfile(base .. ext) then
                    return base .. ext
                end
            end
        end
        return nil
    end

    function Cape.loadFolder(self, dir)
        if not (listfiles and readfile and writefile) then
            return false
        end
        local ok, list = pcall(listfiles, dir)
        if not ok or type(list) ~= "table" then
            return false
        end
        local files = {}
        for _, f in ipairs(list) do
            local lower = f:lower()
            if lower:match("%.png$") or lower:match("%.jpe?g$") then
                files[#files + 1] = f
            end
        end
        table.sort(files)
        for _, old in ipairs(self.frameCopies or {}) do
            if delfile and isfile(old) then
                pcall(delfile, old)
            end
        end
        self.frameCopies = {}
        table.clear(self.frames)
        if makefolder and isfolder and not isfolder("brutality/_frames") then
            pcall(makefolder, "brutality/_frames")
        end
        hookState.capeSerial = hookState.capeSerial + 1
        for i, f in ipairs(files) do
            local okR, data = pcall(readfile, f)
            if okR and type(data) == "string" then
                local copy = "brutality/_frames/" .. hookState.capeSerial .. "_" .. i .. (f:match("%.%w+$") or ".png")
                if pcall(writefile, copy, data) then
                    self.frameCopies[#self.frameCopies + 1] = copy
                    local okA, id = pcall(getcustomasset, copy)
                    if okA and type(id) == "string" then
                        self.frames[#self.frames + 1] = id
                    end
                end
            end
        end
        return #self.frames > 0
    end
    local FRAME_DIR = "isreal/cape_anim_v1/"
    local FRAME_COUNT = 24
    local GLOW = Color3.fromRGB(170, 0, 0)
    local LIGHT = Color3.fromRGB(255, 30, 30)

    function Cape.loadFrames(self)
        table.clear(self.frames)
        for i = 0, FRAME_COUNT - 1 do
            local path = FRAME_DIR .. string.format("f%02d.png", i)
            if not isfile(path) then
                table.clear(self.frames)
                return false
            end
            local ok, id = pcall(getcustomasset, path)
            if not ok or type(id) ~= "string" then
                table.clear(self.frames)
                return false
            end
            self.frames[#self.frames + 1] = id
        end
        return true
    end
    hookState.capeSerial = (hookState.capeSerial or 0)

    function Cape.loadImage(self)
        self.image, self.custom = nil, false
        table.clear(self.frames)
        if not (getcustomasset and isfile) then
            return
        end
        local picked, folder = self:imagePath()
        self.missing = self.settings.image ~= "" and picked == nil and folder == nil
        local files = FILES
        if folder and self:loadFolder(folder) then
            self.image = self.frames[1]
            self.art = "isreal_custom_" .. hookState.capeSerial
            self.custom = true
            return
        elseif picked then
            files = { picked, FILES[3] }
        elseif not isfile(FILES[1]) and not isfile(FILES[2]) and self:loadFrames() then
            hookState.capeSerial = hookState.capeSerial + 1
            self.image = self.frames[1]
            self.art = "isreal_custom_" .. hookState.capeSerial
            return
        end
        for i, path in ipairs(files) do
            if isfile(path) then
                hookState.capeSerial = hookState.capeSerial + 1
                local serial = hookState.capeSerial
                local load = path
                if readfile and writefile then
                    local okR, data = pcall(readfile, path)
                    if okR and type(data) == "string" then
                        local copy = "isreal/_cape_" .. serial .. (path:match("%.%w+$") or ".png")
                        if pcall(writefile, copy, data) then
                            load = copy
                            if self.lastCopy and delfile and isfile(self.lastCopy) then
                                pcall(delfile, self.lastCopy)
                            end
                            self.lastCopy = copy
                        end
                    end
                end
                local ok, id = pcall(getcustomasset, load)
                if ok and type(id) == "string" then
                    self.image = id
                    self.custom = i < #files
                    self.art = "isreal_custom_" .. serial
                    return
                end
            end
        end
    end

    hookState.capeLookFn = function(player, skin, cape)
        local sk = hookState.skinLookFn
        if sk then
            local okS, s2 = pcall(sk, player, skin)
            if okS and s2 then
                skin = s2
            end
        end
        local c = hookState.capeMod
        local me = player == LocalPlayer
            or (player ~= nil and player == Subject.me and player.UserId == LocalPlayer.UserId)
        if c and c.enabled and c.image and c.art and me then
            return skin, c.art
        end
        return skin, cape
    end

    hookState.capeImageFn = function(art, face)
        local c = hookState.capeMod
        if c and c.image and art == c.art and (face == Enum.NormalId.Front or face == Enum.NormalId.Back) then
            return c.image
        end
        return nil
    end

    hookState.capeMod = Cape
    if not hookState.capeHooked then
        local lookOf = Body.lookOf
        Body.lookOf = function(player, ...)
            local skin, cape = lookOf(player, ...)
            local fn = hookState.capeLookFn
            if fn then
                local ok, s2, c2 = pcall(fn, player, skin, cape)
                if ok then
                    return s2, c2
                end
            end
            return skin, cape
        end
        local artModule = ClientFolder:FindFirstChild("Art", true)
        local okA, Art = pcall(function()
            return artModule and require(artModule)
        end)
        if okA and type(Art) == "table" and type(Art.capeImage) == "function" then
            local capeImage = Art.capeImage
            Art.capeImage = function(art, face, ...)
                local fn = hookState.capeImageFn
                if fn then
                    local ok, id = pcall(fn, art, face)
                    if ok and id then
                        return id
                    end
                end
                return capeImage(art, face, ...)
            end
        end
        hookState.capeHooked = true
    end

    function Cape.onSetting(self, key)
        if key == "image" and self.enabled then
            self:loadImage()
            hudDirty = true
        end
    end

    function Cape.onEnable(self)
        self:loadImage()
        if not self.image then
            warn("[Brutality] Cape: no image found (isreal/cape.png) or executor lacks getcustomasset")
        end
    end

    function Cape.dress(self, b, frame, t, lit)
        if not (b and b.cape == self.art and b.capePart and b.capePart.Parent) then
            return
        end
        if frame and b.capeTex then
            for _, tex in ipairs(b.capeTex) do
                if tex.Texture ~= frame then
                    tex.Texture = frame
                end
            end
        end
        local part = b.capePart
        if self.settings.glow then
            if part.Material ~= Enum.Material.Neon then
                part.Material = Enum.Material.Neon
            end
            local glow = self.settings.color:Lerp(Color3.new(0, 0, 0), 0.33)
            if part.Color ~= glow then
                part.Color = glow
            end
        elseif part.Material == Enum.Material.Neon then
            part.Material = Enum.Material.SmoothPlastic
        end
        local light = part:FindFirstChild("BrutalityGlow")
        if lit and self.settings.light then
            if not light then
                light = Instance.new("PointLight")
                light.Name = "BrutalityGlow"
                light.Range = 10
                light.Shadows = false
                light.Parent = part
            end
            light.Color = self.settings.color
            light.Brightness = 1.4 + 0.9 * math.sin(t * 2 * math.pi / 2)
        elseif light then
            light:Destroy()
        end
    end

    local function seq(a, b)
        return ColorSequence.new(a, b)
    end

    function Cape.addVfx(self, part)
        local fx = Instance.new("Folder")
        fx.Name = "BrutalityVfx"
        local size = part.Size
        local c = self.settings.color
        local black = Color3.new(0, 0, 0)
        local warm = Color3.fromRGB(255, 200, 120)
        self.vfxColor = c
        local embers = Instance.new("ParticleEmitter")
        embers.Texture = "rbxasset://textures/particles/sparkles_main.dds"
        embers.Color = seq(c:Lerp(warm, 0.45), c:Lerp(black, 0.2))
        embers.LightEmission = 1
        embers.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(1, 0) })
        embers.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.1), NumberSequenceKeypoint.new(1, 1) })
        embers.Lifetime = NumberRange.new(0.6, 1.2)
        embers.Rate = 28
        embers.Speed = NumberRange.new(1, 3)
        embers.SpreadAngle = Vector2.new(30, 30)
        embers.Acceleration = Vector3.new(0, 4, 0)
        embers.Drag = 2
        embers.EmissionDirection = Enum.NormalId.Back
        embers.Parent = part
        local flame = Instance.new("ParticleEmitter")
        flame.Texture = "rbxasset://textures/particles/fire_main.dds"
        flame.Color = seq(c:Lerp(warm, 0.2), c:Lerp(black, 0.55))
        flame.LightEmission = 0.8
        flame.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.9), NumberSequenceKeypoint.new(1, 0.1) })
        flame.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.55), NumberSequenceKeypoint.new(1, 1) })
        flame.Lifetime = NumberRange.new(0.25, 0.45)
        flame.Rate = 18
        flame.Speed = NumberRange.new(0.5, 1.5)
        flame.EmissionDirection = Enum.NormalId.Bottom
        flame.Parent = part
        local a0 = Instance.new("Attachment")
        a0.Position = Vector3.new(-size.X / 2, -size.Y / 2, 0)
        a0.Parent = part
        local a1 = Instance.new("Attachment")
        a1.Position = Vector3.new(size.X / 2, -size.Y / 2, 0)
        a1.Parent = part
        local trail = Instance.new("Trail")
        trail.Attachment0, trail.Attachment1 = a0, a1
        trail.Color = seq(c, c:Lerp(black, 0.65))
        trail.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(1, 1) })
        trail.Lifetime = 0.3
        trail.LightEmission = 1
        trail.FaceCamera = true
        trail.Parent = part
        local hl = Instance.new("Highlight")
        hl.Adornee = part
        hl.FillColor = c
        hl.FillTransparency = 0.9
        hl.OutlineColor = c:Lerp(Color3.new(1, 1, 1), 0.2)
        hl.OutlineTransparency = 0
        hl.DepthMode = Enum.HighlightDepthMode.Occluded
        hl.Parent = part
        fx:SetAttribute("on", true)
        fx.Parent = part
        self.vfx = { part = part, items = { embers, flame, a0, a1, trail, hl }, folder = fx, hl = hl }
    end

    function Cape.clearVfx(self)
        local v = self.vfx
        if not v then
            return
        end
        for _, it in ipairs(v.items) do
            pcall(function()
                it:Destroy()
            end)
        end
        pcall(function()
            v.folder:Destroy()
        end)
        self.vfx = nil
    end

    function Cape.onRender(self)
        if not self.art then
            return
        end
        local t = os.clock()
        local frame
        local n = #self.frames
        if n > 1 then
            if self.settings.animate then
                frame = self.frames[floor(t * clamp(self.settings.fps, 1, 30)) % n + 1]
            else
                frame = self.frames[1]
            end
        end
        local rp = hookState.redpack
        local b = rp and rp.localBody and rp:localBody()
        self:dress(b, frame, t, true)
        local part = b and b.cape == self.art and b.capePart
        if self.settings.vfx and part and part.Parent then
            if not self.vfx or self.vfx.part ~= part or self.vfxColor ~= self.settings.color then
                self:clearVfx()
                self:addVfx(part)
            end
            self.vfx.hl.OutlineTransparency = 0.25 - 0.25 * math.sin(t * math.pi)
        elseif self.vfx then
            self:clearVfx()
        end
        for inv in pairs(hookState.redInv or {}) do
            self:dress(inv, frame, t, false)
        end
    end

    function Cape.onDisable(self)
        self:clearVfx()
        self.art = nil
    end
end

---------------------------------------------------------------------------
-- module : SkinChanger
---------------------------------------------------------------------------

do
    local SkinChanger = register({
        name = "SkinChanger",
        category = "Visual",
        settings = {
            player = "",
        },
        tag = function(self)
            return self.status
        end,
    })

    local SkinData = need(Shared, "SkinData")
    local Assets = need(ClientFolder, "Assets")
    local DIR = "isreal/_skin/"
    local Http = game:GetService("HttpService")

    local CRC = {}
    for i = 0, 255 do
        local c = i
        for _ = 1, 8 do
            if bit32.band(c, 1) == 1 then
                c = bit32.bxor(0xEDB88320, bit32.rshift(c, 1))
            else
                c = bit32.rshift(c, 1)
            end
        end
        CRC[i] = c
    end

    local function crc32(s)
        local c = 0xFFFFFFFF
        for i = 1, #s do
            c = bit32.bxor(CRC[bit32.band(bit32.bxor(c, string.byte(s, i)), 255)], bit32.rshift(c, 8))
        end
        return bit32.bxor(c, 0xFFFFFFFF)
    end

    local function chunk(kind, data)
        return string.pack(">I4", #data) .. kind .. data .. string.pack(">I4", crc32(kind .. data))
    end

    local function encodePng(w, h, pixel)
        local raw = buffer.create(h * (w * 4 + 1))
        local o = 0
        for y = 0, h - 1 do
            buffer.writeu8(raw, o, 0)
            o += 1
            for x = 0, w - 1 do
                local r, g, b, a = pixel(x, y)
                buffer.writeu8(raw, o, r)
                buffer.writeu8(raw, o + 1, g)
                buffer.writeu8(raw, o + 2, b)
                buffer.writeu8(raw, o + 3, a)
                o += 4
            end
        end
        local s = buffer.tostring(raw)
        local a1, b1 = 1, 0
        for i = 1, #s do
            a1 = (a1 + string.byte(s, i)) % 65521
            b1 = (b1 + a1) % 65521
        end
        local parts = { "\120\1" }
        local n, i = #s, 1
        repeat
            local len = min(65535, n - i + 1)
            local final = (i + len > n) and 1 or 0
            parts[#parts + 1] = string.pack("<BI2I2", final, len, 65535 - len) .. string.sub(s, i, i + len - 1)
            i += len
        until i > n
        parts[#parts + 1] = string.pack(">I4", b1 * 65536 + a1)
        return "\137PNG\r\n\26\n"
            .. chunk("IHDR", string.pack(">I4I4BBBBB", w, h, 8, 6, 0, 0, 0))
            .. chunk("IDAT", table.concat(parts))
            .. chunk("IEND", "")
    end

    local LBASE = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
    local LEXT = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
    local DBASE = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
    local DEXT = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
    local ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

    local function huff(len, n)
        local count, sym, offs = {}, {}, {}
        for l = 0, 15 do
            count[l] = 0
        end
        for i = 1, n do
            count[len[i]] += 1
        end
        count[0] = 0
        offs[1] = 0
        for l = 1, 14 do
            offs[l + 1] = offs[l] + count[l]
        end
        for i = 1, n do
            local l = len[i]
            if l ~= 0 then
                sym[offs[l]] = i - 1
                offs[l] += 1
            end
        end
        return { count = count, sym = sym }
    end

    local FIXED_L, FIXED_D
    do
        local ll = {}
        for i = 1, 288 do
            ll[i] = i <= 144 and 8 or i <= 256 and 9 or i <= 280 and 7 or 8
        end
        local dl = {}
        for i = 1, 30 do
            dl[i] = 5
        end
        FIXED_L, FIXED_D = huff(ll, 288), huff(dl, 30)
    end

    local function inflate(s, p)
        local out, n = {}, 0
        local bb, bc = 0, 0
        local function bits(k)
            while bc < k do
                local byte = string.byte(s, p)
                if not byte then
                    error("png data truncated", 0)
                end
                bb += bit32.lshift(byte, bc)
                p += 1
                bc += 8
            end
            local v = bit32.band(bb, bit32.lshift(1, k) - 1)
            bb = bit32.rshift(bb, k)
            bc -= k
            return v
        end
        local function decode(h)
            local count, sym = h.count, h.sym
            local code, first, index = 0, 0, 0
            for l = 1, 15 do
                code += bits(1)
                local c = count[l]
                if code - c < first then
                    return sym[index + code - first]
                end
                index += c
                first = (first + c) * 2
                code *= 2
            end
            error("png bad huffman code", 0)
        end
        repeat
            local final = bits(1)
            local kind = bits(2)
            if kind == 0 then
                bb, bc = 0, 0
                local len = string.unpack("<I2", s, p)
                p += 4
                for i = 0, len - 1 do
                    n += 1
                    out[n] = string.byte(s, p + i)
                end
                p += len
            else
                local lit, dist
                if kind == 1 then
                    lit, dist = FIXED_L, FIXED_D
                elseif kind == 2 then
                    local hlit = bits(5) + 257
                    local hdist = bits(5) + 1
                    local hclen = bits(4) + 4
                    local cl = {}
                    for i = 1, 19 do
                        cl[i] = 0
                    end
                    for i = 1, hclen do
                        cl[ORDER[i] + 1] = bits(3)
                    end
                    local ch = huff(cl, 19)
                    local lens, i = {}, 0
                    while i < hlit + hdist do
                        local sy = decode(ch)
                        if sy < 16 then
                            i += 1
                            lens[i] = sy
                        else
                            local rep, val = 0, 0
                            if sy == 16 then
                                if i == 0 then
                                    error("png bad length repeat", 0)
                                end
                                val = lens[i]
                                rep = 3 + bits(2)
                            elseif sy == 17 then
                                rep = 3 + bits(3)
                            else
                                rep = 11 + bits(7)
                            end
                            for _ = 1, rep do
                                i += 1
                                lens[i] = val
                            end
                        end
                    end
                    lit = huff(table.move(lens, 1, hlit, 1, {}), hlit)
                    dist = huff(table.move(lens, hlit + 1, hlit + hdist, 1, {}), hdist)
                else
                    error("png bad block type", 0)
                end
                while true do
                    local sy = decode(lit)
                    if sy < 256 then
                        n += 1
                        out[n] = sy
                    elseif sy == 256 then
                        break
                    else
                        sy -= 256
                        local len = LBASE[sy] + bits(LEXT[sy])
                        local ds = decode(dist) + 1
                        local back = DBASE[ds] + bits(DEXT[ds])
                        if back > n then
                            error("png bad distance", 0)
                        end
                        for _ = 1, len do
                            n += 1
                            out[n] = out[n - back]
                        end
                    end
                end
            end
        until final == 1
        return out, n
    end

    local CHANNELS = { [0] = 1, [2] = 3, [3] = 1, [4] = 2, [6] = 4 }

    local function decodePng(data)
        if string.sub(data, 1, 8) ~= "\137PNG\r\n\26\n" then
            error("not a png", 0)
        end
        local p = 9
        local w, h, depth, ctype, inter
        local idat, pal, trns = {}, nil, nil
        while p + 7 <= #data do
            local len = string.unpack(">I4", data, p)
            local kind = string.sub(data, p + 4, p + 7)
            local body = string.sub(data, p + 8, p + 7 + len)
            p += 12 + len
            if kind == "IHDR" then
                local _cm, _fm
                w, h, depth, ctype, _cm, _fm, inter = string.unpack(">I4I4BBBBB", body)
            elseif kind == "PLTE" then
                pal = body
            elseif kind == "tRNS" then
                trns = body
            elseif kind == "IDAT" then
                idat[#idat + 1] = body
            elseif kind == "IEND" then
                break
            end
        end
        local ch = CHANNELS[ctype or -1]
        if not w or depth ~= 8 or inter ~= 0 or not ch or (ctype == 3 and not pal) then
            error(string.format("png format unsupported (depth %s, type %s, interlace %s)", tostring(depth), tostring(ctype), tostring(inter)), 0)
        end
        local raw = inflate(table.concat(idat), 3)
        local stride = w * ch
        if #raw < h * (stride + 1) then
            error("png pixel data short", 0)
        end
        local px = table.create(w * h * 4, 0)
        local prev, cur = table.create(stride, 0), table.create(stride, 0)
        local q = 1
        for y = 0, h - 1 do
            local f = raw[q]
            q += 1
            for i = 1, stride do
                local x = raw[q]
                q += 1
                local a = i > ch and cur[i - ch] or 0
                local b = prev[i]
                if f == 1 then
                    x += a
                elseif f == 2 then
                    x += b
                elseif f == 3 then
                    x += (a + b) // 2
                elseif f == 4 then
                    local c = i > ch and prev[i - ch] or 0
                    local pp = a + b - c
                    local pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                    if pa <= pb and pa <= pc then
                        x += a
                    elseif pb <= pc then
                        x += b
                    else
                        x += c
                    end
                end
                cur[i] = x % 256
            end
            for xx = 0, w - 1 do
                local o, s = (y * w + xx) * 4, xx * ch
                local r, g, b, a
                if ctype == 6 then
                    r, g, b, a = cur[s + 1], cur[s + 2], cur[s + 3], cur[s + 4]
                elseif ctype == 2 then
                    r, g, b, a = cur[s + 1], cur[s + 2], cur[s + 3], 255
                elseif ctype == 0 then
                    r, g, b, a = cur[s + 1], cur[s + 1], cur[s + 1], 255
                elseif ctype == 4 then
                    r, g, b, a = cur[s + 1], cur[s + 1], cur[s + 1], cur[s + 2]
                else
                    local idx = cur[s + 1]
                    r, g, b = string.byte(pal, idx * 3 + 1, idx * 3 + 3)
                    a = trns and string.byte(trns, idx + 1) or 255
                end
                px[o + 1], px[o + 2], px[o + 3], px[o + 4] = r or 0, g or 0, b or 0, a or 255
            end
            prev, cur = cur, prev
        end
        return w, h, px
    end

    local LEGACY_COPY = {
        { 4, 16, 16, 32, 4, 4 }, { 8, 16, 16, 32, 4, 4 }, { 0, 20, 24, 32, 4, 12 }, { 4, 20, 16, 32, 4, 12 },
        { 8, 20, 8, 32, 4, 12 }, { 12, 20, 16, 32, 4, 12 }, { 44, 16, -8, 32, 4, 4 }, { 48, 16, -8, 32, 4, 4 },
        { 40, 20, 0, 32, 4, 12 }, { 44, 20, -8, 32, 4, 12 }, { 48, 20, -16, 32, 4, 12 }, { 52, 20, -8, 32, 4, 12 },
    }

    local function toModern(w, h, px)
        if h == w then
            return px
        end
        if h * 2 ~= w then
            error(string.format("skin size %dx%d unsupported", w, h), 0)
        end
        local S = w // 64
        local out = table.move(px, 1, #px, 1, table.create(w * w * 4, 0))
        local hatOpaque = true
        for y = 0, 32 * S - 1 do
            for x = 32 * S, 64 * S - 1 do
                if px[(y * w + x) * 4 + 4] < 128 then
                    hatOpaque = false
                end
            end
        end
        if hatOpaque then
            for y = 0, 32 * S - 1 do
                for x = 32 * S, 64 * S - 1 do
                    out[(y * w + x) * 4 + 4] = 0
                end
            end
        end
        for _, c in ipairs(LEGACY_COPY) do
            local sx, sy, dx, dy, cw, chh = c[1] * S, c[2] * S, c[3] * S, c[4] * S, c[5] * S, c[6] * S
            for j = 0, chh - 1 do
                for i = 0, cw - 1 do
                    local so = ((sy + j) * w + sx + i) * 4
                    local doo = ((sy + dy + j) * w + sx + dx + cw - 1 - i) * 4
                    for k = 1, 4 do
                        out[doo + k] = out[so + k]
                    end
                end
            end
        end
        return out
    end

    local BOXES = {
        { "head", 0, 0, 32, 0, 8, 8, 8 },
        { "body", 16, 16, 16, 32, 8, 12, 4 },
        { "rArm", 40, 16, 40, 32, 4, 12, 4 },
        { "lArm", 32, 48, 48, 48, 4, 12, 4 },
        { "rLeg", 0, 16, 0, 32, 4, 12, 4 },
        { "lLeg", 16, 48, 0, 48, 4, 12, 4 },
    }

    local function faceRects(u, v, w, h, d)
        return {
            top = { u + d, v, w, d },
            bottom = { u + d + w, v, w, d },
            right = { u, v + d, d, h },
            front = { u + d, v + d, w, h },
            left = { u + d + w, v + d, d, h },
            back = { u + 2 * d + w, v + d, w, h },
        }
    end

    local FACE_ORDER = { "front", "back", "right", "left", "top", "bottom" }

    local function cell(face, i, j, w, h, d)
        if face == "front" then
            return i, j, 0
        elseif face == "back" then
            return w - 1 - i, j, d - 1
        elseif face == "right" then
            return 0, j, d - 1 - i
        elseif face == "left" then
            return w - 1, j, i
        elseif face == "top" then
            return i, 0, d - 1 - j
        end
        return i, h - 1, j
    end

    function SkinChanger.build(self, png, slim, serial)
        local w, h, px = decodePng(png)
        if w % 64 ~= 0 or w < 64 then
            error(string.format("skin size %dx%d unsupported", w, h), 0)
        end
        px = toModern(w, h, px)
        local S = w // 64
        local up = max(1, 8 // S)
        local function at(u, v)
            local o = (v * w + u) * 4
            return px[o + 1], px[o + 2], px[o + 3], px[o + 4]
        end
        local key = "isreal_skin" .. serial
        local images, files = {}, {}
        local palette, palIdx, voxels = {}, {}, {}
        for _, bx in ipairs(BOXES) do
            local name, bu, bv, ou, ov, bw, bh, bd = table.unpack(bx)
            if slim and (name == "rArm" or name == "lArm") then
                bw = 3
            end
            for _, overlay in ipairs({ false, true }) do
                local rects = faceRects(overlay and ou or bu, overlay and ov or bv, bw, bh, bd)
                local claimed, list = {}, {}
                for _, face in ipairs(FACE_ORDER) do
                    local r = rects[face]
                    local fw, fh = r[3] * S, r[4] * S
                    local x0, y0 = r[1] * S, r[2] * S
                    local any = false
                    for y = 0, fh - 1 do
                        for x = 0, fw - 1 do
                            local _, _, _, a = at(x0 + x, y0 + y)
                            if a > 0 then
                                any = true
                                break
                            end
                        end
                        if any then
                            break
                        end
                    end
                    if not overlay or any then
                        local data = encodePng(fw * up, fh * up, function(x, y)
                            local r1, g1, b1, a1 = at(x0 + x // up, y0 + y // up)
                            return r1, g1, b1, overlay and a1 or 255
                        end)
                        local path = DIR .. serial .. "_" .. name .. (overlay and "O_" or "_") .. face .. ".png"
                        writefile(path, data)
                        files[#files + 1] = path
                        local id = getcustomasset(path)
                        images[key .. "_" .. name .. (overlay and "O_" or "_") .. face] = id
                    end
                    if overlay and any then
                        for j = 0, r[4] - 1 do
                            local runStart, runColor
                            local function flush(endI)
                                if runStart then
                                    local x1, y1, z1 = cell(face, runStart, j, bw, bh, bd)
                                    local x2, y2, z2 = cell(face, endI, j, bw, bh, bd)
                                    local lx, ly, lz = min(x1, x2), min(y1, y2), min(z1, z2)
                                    list[#list + 1] = { lx, ly, lz, abs(x2 - x1) + 1, abs(y2 - y1) + 1, abs(z2 - z1) + 1, runColor }
                                    runStart, runColor = nil, nil
                                end
                            end
                            for i = 0, r[3] - 1 do
                                local r1, g1, b1, a1 = at(x0 + i * S, y0 + j * S)
                                local cx, cy, cz = cell(face, i, j, bw, bh, bd)
                                local ck = cx * 4096 + cy * 64 + cz
                                if a1 >= 64 and not claimed[ck] then
                                    claimed[ck] = true
                                    local hex = string.format("%02x%02x%02x", r1, g1, b1)
                                    local idx = palIdx[hex]
                                    if not idx then
                                        palette[#palette + 1] = hex
                                        idx = #palette
                                        palIdx[hex] = idx
                                    end
                                    if runColor ~= idx then
                                        flush(i - 1)
                                        runStart, runColor = i, idx
                                    end
                                else
                                    flush(i - 1)
                                end
                            end
                            flush(r[3] - 1)
                        end
                    end
                end
                if overlay and #list > 0 then
                    local flat = table.create(#list * 7)
                    for _, vx in ipairs(list) do
                        for k = 1, 7 do
                            flat[#flat + 1] = vx[k]
                        end
                    end
                    voxels[name] = flat
                end
            end
        end
        return key, images, files, { slim = slim == true, palette = palette, voxels = voxels }
    end

    local function httpGet(url)
        local ok, res = pcall(request, { Url = url, Method = "GET" })
        if not ok or type(res) ~= "table" then
            return nil, "request failed"
        end
        if res.StatusCode ~= 200 then
            return nil, "http " .. tostring(res.StatusCode)
        end
        return res.Body
    end

    function SkinChanger.fetch(self, input)
        if input:lower():match("%.png$") then
            local path = "isreal/skins/" .. input
            if not (isfile and readfile and isfile(path)) then
                return nil, "no file " .. path
            end
            local png = readfile(path)
            if png:sub(2, 4) ~= "PNG" then
                return nil, "not a png"
            end
            return png, input:lower():find("slim") ~= nil, input:gsub("%.[Pp][Nn][Gg]$", "")
        end
        local uuid = input:gsub("-", "")
        if not (#uuid == 32 and uuid:match("^%x+$")) then
            if not input:match("^[%w_]+$") or #input > 16 then
                return nil, "bad name"
            end
            local body, err = httpGet("https://api.mojang.com/users/profiles/minecraft/" .. input)
            if not body then
                return nil, err == "http 404" and "no such player" or err
            end
            local ok, prof = pcall(Http.JSONDecode, Http, body)
            if not ok or type(prof) ~= "table" or type(prof.id) ~= "string" then
                return nil, "bad profile"
            end
            uuid = prof.id
        end
        local body, err = httpGet("https://sessionserver.mojang.com/session/minecraft/profile/" .. uuid)
        if not body then
            return nil, err
        end
        local ok, prof = pcall(Http.JSONDecode, Http, body)
        local prop = ok and type(prof) == "table" and type(prof.properties) == "table" and prof.properties[1]
        if not (prop and type(prop.value) == "string") then
            return nil, "no textures"
        end
        local okT, tex = pcall(function()
            return Http:JSONDecode(crypt.base64decode(prop.value))
        end)
        local skin = okT and type(tex) == "table" and type(tex.textures) == "table" and tex.textures.SKIN
        if not (skin and type(skin.url) == "string") then
            return nil, "default skin"
        end
        local slim = type(skin.metadata) == "table" and skin.metadata.model == "slim"
        local png, errP = httpGet((skin.url:gsub("^http:", "https:")))
        if not png then
            return nil, errP
        end
        return png, slim, prof.name
    end

    local function isSelf(player)
        if player == LocalPlayer then
            return true
        end
        return player ~= nil and player == Subject.me and player.UserId == LocalPlayer.UserId
    end

    hookState.skinLookFn = function(player)
        local m = hookState.skinMod
        if m and m.enabled and m.key and isSelf(player) then
            return m.key
        end
        return nil
    end
    hookState.skinMod = SkinChanger
    hookState.skinSerial = hookState.skinSerial or 0

    function SkinChanger.apply(self)
        local input = (self.settings.player or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if input == "" then
            self.key, self.loadedFor = nil, nil
            self.status = "no player"
            hudDirty = true
            return
        end
        if self.key and self.loadedFor == input then
            return
        end
        local localFile = input:lower():match("%.png$") ~= nil
        if not (getcustomasset and writefile and (localFile or (request and crypt and crypt.base64decode))) then
            self.status = "executor missing"
            hudDirty = true
            return
        end
        self.job = (self.job or 0) + 1
        local job = self.job
        self.status = "loading"
        hudDirty = true
        task.spawn(function()
            local ok, err = pcall(function()
                local png, slim, name = self:fetch(input)
                if job ~= self.job then
                    return
                end
                if not png then
                    error(slim, 0)
                end
                if makefolder and isfolder and not isfolder("isreal/_skin") then
                    makefolder("isreal/_skin")
                end
                hookState.skinSerial += 1
                local key, images, files, entry = self:build(png, slim, hookState.skinSerial)
                if job ~= self.job then
                    return
                end
                for k, id in pairs(images) do
                    Assets.cosmetics[k] = id
                end
                SkinData.skins[key] = entry
                local old = self.files
                self.files = files
                self.key, self.loadedFor = key, input
                self.status = (name or input) .. (slim and " slim" or "")
                if old and delfile then
                    for _, f in ipairs(old) do
                        pcall(delfile, f)
                    end
                end
            end)
            if not ok and job == self.job then
                self.status = tostring(err)
                warn("[Brutality] SkinChanger: " .. tostring(err))
            end
            hudDirty = true
        end)
    end

    function SkinChanger.onSetting(self, key)
        if key == "player" and self.enabled then
            self:apply()
        end
    end

    function SkinChanger.onEnable(self)
        self:apply()
    end

    function SkinChanger.onDisable(self)
        self.job = (self.job or 0) + 1
        if self.status == "loading" then
            self.status = nil
        end
    end
end

---------------------------------------------------------------------------
-- module : Spammer
---------------------------------------------------------------------------

do
    local Spammer = register({
        name = "Spammer",
        category = "World",
        settings = {
            interval = 6,
            spam = false,
            killSay = true,
            auraOnly = false,
            auraWindow = 2,
        },
        sent = 0,
        nextAt = 0,
        line = 0,
        tag = function(self)
            return tostring(self.sent)
        end,
    })

    local LINES = {
        "Brutality on top",
        "get good, get Brutality",
        "Brutality client > your skill",
        "imagine not using Brutality",
        "Brutality says hi",
    }
    local KILL_LINE = "im just better! gg"

    function Spammer.say(self, text)
        local tcs = game:GetService("TextChatService")
        local channels = tcs:FindFirstChild("TextChannels")
        local general = channels and channels:FindFirstChild("RBXGeneral")
        if not general then
            return false
        end
        task.spawn(function()
            local ok = pcall(general.SendAsync, general, text)
            if ok then
                self.sent = self.sent + 1
                hudDirty = true
            end
        end)
        return true
    end

    function Spammer.onEnable(self)
        self.nextAt = os.clock() + 1
        self.kills = (LocalPlayer:GetAttribute("Kills") or 0) + (LocalPlayer:GetAttribute("FinalKills") or 0)
        hookState.spammerMod = self
        if hookState.spammerKillConn then
            for _, c in ipairs(hookState.spammerKillConn) do
                pcall(function()
                    c:Disconnect()
                end)
            end
            hookState.spammerKillConn = nil
        end
        if not hookState.spammerKillConn2 then
            local function onKill()
                local sp = hookState.spammerMod
                if sp and sp.onKill then
                    pcall(sp.onKill, sp)
                end
            end
            hookState.spammerKillConn2 = {
                LocalPlayer:GetAttributeChangedSignal("Kills"):Connect(onKill),
                LocalPlayer:GetAttributeChangedSignal("FinalKills"):Connect(onKill),
            }
        end
    end

    function Spammer.onKill(self)
        local k = (LocalPlayer:GetAttribute("Kills") or 0) + (LocalPlayer:GetAttribute("FinalKills") or 0)
        local up = k > (self.kills or 0)
        self.kills = k
        if not (up and self.enabled and alive and self.settings.killSay) then
            return
        end
        if self.settings.auraOnly then
            local swing = KillAura.lastSwing
            if not (KillAura.enabled and swing and swing.player and os.clock() - swing.at <= self.settings.auraWindow) then
                return
            end
        end
        local now = os.clock()
        if self.lastKillSay and now - self.lastKillSay < 1.5 then
            return
        end
        self.lastKillSay = now
        self:say(KILL_LINE)
        self.nextAt = math.max(self.nextAt, now + 3)
    end

    function Spammer.onTick(self)
        if not self.settings.spam then
            return
        end
        local now = os.clock()
        if now < self.nextAt then
            return
        end
        self.nextAt = now + clamp(self.settings.interval, 3, 60)
        self.line = self.line % #LINES + 1
        self:say(LINES[self.line])
    end
end

---------------------------------------------------------------------------
-- module : AutoLeave
---------------------------------------------------------------------------

do
    local AutoLeave = register({
        name = "AutoLeave",
        category = "World",
        settings = {
            mode = "Play again",
            delay = 2,
            announce = true,
        },
        rounds = 0,
        tag = function(self)
            return self.settings.mode
        end,
    })
    AutoLeave.choices = { mode = { "Play again", "Lobby" } }

    function AutoLeave.out(self)
        if LocalPlayer:GetAttribute("Spectator") == true then
            return true
        end
        local match = ReplicatedStorage:FindFirstChild("Match")
        local team = LocalPlayer:GetAttribute("Team") or 0
        if match and team ~= 0 and LocalPlayer:GetAttribute("Dead") == true
            and match:GetAttribute("Bed" .. team) == false then
            return true
        end
        return false
    end

    function AutoLeave.send(self, action)
        local ok = pcall(Inv.act, "spec", action)
        if ok then
            return true
        end
        local okS, seq = pcall(debug.getupvalue, Inv.act, 1)
        if okS and type(seq) == "number" then
            pcall(debug.setupvalue, Inv.act, 1, seq + 1)
            return pcall(function()
                Remotes.Act:FireServer(seq + 1, "spec", action)
            end)
        end
        return false
    end

    function AutoLeave.say(self, text)
        local chatModule = ClientFolder:FindFirstChild("Chat")
        if not chatModule then
            return
        end
        local S = "\u{A7}"
        task.spawn(pcall, function()
            require(chatModule).add(S .. "4[" .. S .. "cB" .. S .. "4] " .. S .. "f" .. text)
        end)
    end

    function AutoLeave.onEnable(self)
        self.at = nil
        self.done = false
    end

    function AutoLeave.onTick(self)
        if not self:out() then
            self.at = nil
            self.done = false
            return
        end
        if self.done then
            return
        end
        local now = os.clock()
        if not self.at then
            self.at = now + clamp(self.settings.delay, 0, 15)
            if self.settings.announce then
                self:say(string.format("AutoLeave: %s in %.1fs", self.settings.mode, self.settings.delay))
            end
            return
        end
        if now < self.at then
            return
        end
        self.done = true
        if self:send(self.settings.mode == "Lobby" and "lobby" or "again") then
            self.rounds = self.rounds + 1
            hudDirty = true
        end
    end
end

---------------------------------------------------------------------------
-- module : NameHider
---------------------------------------------------------------------------

do
    local NameHider = register({
        name = "NameHider",
        category = "Visual",
        settings = {
            alias = "Brutality",
            chat = true,
            gui = true,
        },
        replaced = 0,
        tag = function(self)
            return tostring(self.settings.alias)
        end,
    })

    local function escapePattern(text)
        return (text:gsub("%p", "%%%0"))
    end

    function NameHider.patterns(self)
        local alias = tostring(self.settings.alias or "")
        if self.cachedAlias ~= alias then
            self.cachedAlias = alias
            self.repl = alias:gsub("%%", "%%%%")
            self.pats = {}
            local seen = {}
            for _, n in ipairs({ LocalPlayer.Name, LocalPlayer.DisplayName }) do
                if type(n) == "string" and #n > 0 and not seen[n] and n ~= alias then
                    seen[n] = true
                    self.pats[#self.pats + 1] = escapePattern(n)
                end
            end
        end
        return self.pats, self.repl
    end

    function NameHider.scrub(self, text)
        if type(text) ~= "string" then
            return text, false
        end
        local pats, repl = self:patterns()
        local hit = false
        for _, pat in ipairs(pats) do
            local out, n = text:gsub(pat, repl)
            if n > 0 then
                text, hit = out, true
            end
        end
        return text, hit
    end

    hookState.nameFn = function(text)
        local nh = hookState.nameMod
        if nh and nh.enabled and nh.settings.chat then
            return (nh:scrub(text))
        end
        return text
    end
    hookState.nameMod = NameHider

    if not hookState.nameChatHooked then
        local chatModule = ClientFolder:FindFirstChild("Chat", true)
        local okC, Chat = pcall(function()
            return chatModule and require(chatModule)
        end)
        if okC and type(Chat) == "table" and type(Chat.add) == "function" then
            local add = Chat.add
            Chat.add = function(text, ...)
                local fn = hookState.nameFn
                if fn then
                    local ok, out = pcall(fn, text)
                    if ok then
                        text = out
                    end
                end
                return add(text, ...)
            end
            hookState.nameChatHooked = true
        end
    end

    hookState.nameTextFn = function(value)
        local nh = hookState.nameMod
        if nh and nh.enabled and nh.settings.gui then
            local out, hit = nh:scrub(value)
            if hit then
                nh.replaced = nh.replaced + 1
                return out
            end
        end
        return value
    end
    if not hookState.nameIndexHooked and hookmetamethod and newcclosure then
        local original
        original = hookmetamethod(game, "__newindex", newcclosure(function(self, key, value)
            if key == "Text" and type(value) == "string" then
                local fn = hookState.nameTextFn
                if fn then
                    local ok, out = pcall(fn, value)
                    if ok and type(out) == "string" then
                        value = out
                    end
                end
            end
            return original(self, key, value)
        end))
        hookState.nameIndexHooked = true
    end

    if not hookState.nameTexts then
        hookState.nameTexts = setmetatable({}, { __mode = "k" })
        local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
        if pg then
            local function track(d)
                if d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox") then
                    hookState.nameTexts[d] = true
                end
            end
            for _, d in ipairs(pg:GetDescendants()) do
                track(d)
            end
            hookState.nameTextConn = pg.DescendantAdded:Connect(track)
        end
    end

    function NameHider.onRender(self)
        if not self.settings.gui then
            return
        end
        local now = os.clock()
        if now < (self.nextScan or 0) then
            return
        end
        self.nextScan = now + 0.25
        for label in pairs(hookState.nameTexts) do
            if label.Parent == nil then
                hookState.nameTexts[label] = nil
            elseif not label:IsA("TextBox") then
                local out, hit = self:scrub(label.Text)
                if hit then
                    label.Text = out
                    self.replaced = self.replaced + 1
                end
            end
        end
    end
end

---------------------------------------------------------------------------
-- module : AutoClicker
---------------------------------------------------------------------------

do
    local AutoClicker = register({
        name = "AutoClicker",
        category = "Combat",
        settings = {
            cps = 12,
            randomize = true,
            playersOnly = true,
        },
        tag = function(self)
            return tostring(self.settings.cps) .. " cps"
        end,
    })

    function AutoClicker.queue(self)
        local tap = Interact.tap
        local okT, target = pcall(debug.getupvalue, tap, 4)
        local okN, n = pcall(debug.getupvalue, tap, 5)
        if not (okN and type(n) == "number") then
            return false
        end
        if self.settings.playersOnly and not (okT and type(target) == "table") then
            return false
        end
        local okL, lock = pcall(debug.getupvalue, Interact.tick, 1)
        if okL and type(lock) == "number" and lock > 0 then
            pcall(debug.setupvalue, Interact.tick, 1, 0)
        end
        debug.setupvalue(tap, 5, n + 1)
        self.clicks = (self.clicks or 0) + 1
        return true
    end

    function AutoClicker.gap(self)
        local g = 1 / clamp(self.settings.cps, 1, 20)
        if self.settings.randomize then
            g = g * (0.85 + math.random() * 0.3)
        end
        return g
    end

    function AutoClicker.onRender(self)
        local cps = self.settings.cps
        if cps <= 0 or UIState.any() or LocalPlayer:GetAttribute("Dead") == true
            or not UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then
            self.nextAt = nil
            return
        end
        local now = os.clock()
        if not self.nextAt then
            self.nextAt = now + self:gap()
            return
        end
        if now >= self.nextAt then
            self:queue()
            self.nextAt = max(self.nextAt + self:gap(), now - 0.05)
        end
    end

    function AutoClicker.onDisable(self)
        self.nextAt = nil
    end
end

---------------------------------------------------------------------------
-- module : ItemReach
---------------------------------------------------------------------------

do
    local Drops = need(ClientFolder, "Drops")
    local ItemReach = register({
        name = "ItemReach",
        category = "World",
        settings = {
            range = 5,
            step = 0.5,
            stopAt = 0.6,
            holdTicks = 12,
            maxDy = 1.5,
            budget = 6,
        },
        picked = 0,
        gaveUp = 0,
        lags = 0,
        spoofed = 0,
        offX = 0,
        offZ = 0,
        debt = 0,
        held = 0,
        ignore = {},
        pickDist = {},
        tag = function(self)
            return string.format("%d | %d lag", self.picked, self.lags)
        end,
    })

    local function dropList()
        local ok, t = pcall(debug.getupvalue, Drops.resync, 1)
        if ok and type(t) == "table" then
            return t
        end
        return nil
    end

    function ItemReach.pick(self, st)
        local list = dropList()
        if not list then
            return nil, 0, 0
        end
        local s = self.settings
        local range = clamp(s.range, 1, 8)
        local stop = clamp(s.stopAt, 0, 2)
        local maxDy = clamp(s.maxDy, 0, 3)
        local now = os.clock()
        local best, bestD, bx, bz, px, pz
        for id, d in pairs(list) do
            local ig = self.ignore[id]
            if not (ig and ig > now) and type(d) == "table" and d.x then
                local ex, ez = d.x - st.x, d.z - st.z
                local fd = sqrt(ex * ex + ez * ez)
                if fd <= range and abs(d.y - st.y) <= maxDy and (not bestD or fd < bestD) then
                    best, bestD, bx, bz, px, pz = id, fd, ex, ez, d.x, d.z
                end
            end
        end
        if not best then
            return nil, 0, 0
        end
        self.tpos = { px, pz }
        if bestD <= stop then
            return best, 0, 0
        end
        local k = (bestD - stop) / bestD
        return best, bx * k, bz * k
    end

    function ItemReach.onTick(self)
        local s = self.settings
        local st = Controller.state()
        local fly = hookState.flyMod
        local blocked = UIState.any()
            or LocalPlayer:GetAttribute("Dead") == true
            or LocalPlayer:GetAttribute("Spectator") == true
            or (fly and fly.enabled)
            or os.clock() < (self.pauseUntil or 0)
        self.debt = math.max(0, self.debt - 0.25)
        local target, wantX, wantZ = nil, 0, 0
        if not blocked then
            target, wantX, wantZ = self:pick(st)
        end
        local dx, dz = wantX - self.offX, wantZ - self.offZ
        local d = sqrt(dx * dx + dz * dz)
        if d > 0.0001 then
            local step = clamp(s.step, 0.1, 1)
            local outward = wantX * wantX + wantZ * wantZ > self.offX * self.offX + self.offZ * self.offZ
            local lim = math.min(step, hookState.offsetAllowance())
            if outward then
                lim = math.min(lim, math.max(0, clamp(s.budget, 1, 12) - self.debt))
            end
            local k = d > lim and lim / d or 1
            local mx, mz = dx * k, dz * k
            self.offX, self.offZ = self.offX + mx, self.offZ + mz
            self.debt = self.debt + sqrt(mx * mx + mz * mz)
            hookState.spendOffset(sqrt(mx * mx + mz * mz))
            d = d - sqrt(mx * mx + mz * mz)
        end
        if target then
            if self.target ~= target then
                self.target = target
                self.held = 0
            end
            if d <= 0.05 then
                self.held = self.held + 1
            end
            if self.held > clamp(s.holdTicks, 2, 40) then
                self.ignore[target] = os.clock() + 6
                self.gaveUp = self.gaveUp + 1
                self.target = nil
            end
        else
            self.target = nil
        end
    end

    function ItemReach.onDisable(self)
        self.offX, self.offZ = 0, 0
        self.target = nil
        self.held = 0
    end

    hookState.reachMod = ItemReach
    hookState.reachEdit = function(buf)
        if not alive then
            return
        end
        local m = hookState.reachMod
        local reachOn = m and m.enabled and m.offX * m.offX + m.offZ * m.offZ >= 1e-6
        local ox, oy, oz = hookState.packetOffset()
        if ox * ox + oy * oy + oz * oz < 1e-6 then
            return
        end
        buffer.writef32(buf, 0, buffer.readf32(buf, 0) + ox)
        if oy ~= 0 then
            buffer.writef32(buf, 4, buffer.readf32(buf, 4) + oy)
        end
        buffer.writef32(buf, 8, buffer.readf32(buf, 8) + oz)
        if reachOn then
            m.spoofed = m.spoofed + 1
        end
    end

    if not hookState.reachHooked and hookmetamethod and getnamecallmethod and newcclosure then
        local moveRemote = MoveRemote
        local original
        original = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
            if self ~= moveRemote then
                return original(self, ...)
            end
            local method = getnamecallmethod()
            if method == "FireServer" then
                local edit = hookState.reachEdit
                local buf = ...
                if edit and typeof(buf) == "buffer" and buffer.len(buf) >= 12 then
                    pcall(edit, buf)
                end
            end
            if setnamecallmethod then
                setnamecallmethod(method)
            end
            return original(self, ...)
        end))
        hookState.reachHooked = true
    end

    if not hookState.reachConns then
        hookState.reachConns = {
            Remotes.Teleport.OnClientEvent:Connect(function()
                local m = hookState.reachMod
                if m and m.enabled then
                    m.lags = m.lags + 1
                    m.offX, m.offZ = 0, 0
                    m.target = nil
                    m.pauseUntil = os.clock() + 2
                    hudDirty = true
                end
            end),
            Remotes.Drops.OnClientEvent:Connect(function(kind, id, who)
                local m = hookState.reachMod
                if not (m and m.enabled and kind == "remove" and who == LocalPlayer.UserId) then
                    return
                end
                if id == m.target and m.tpos then
                    local st = Controller.state()
                    local sx, sz = st.x + m.offX, st.z + m.offZ
                    local real = sqrt((m.tpos[1] - st.x) ^ 2 + (m.tpos[2] - st.z) ^ 2)
                    local sent = sqrt((m.tpos[1] - sx) ^ 2 + (m.tpos[2] - sz) ^ 2)
                    table.insert(m.pickDist, 1, { real = real, sent = sent })
                    m.pickDist[9] = nil
                    m.picked = m.picked + 1
                    m.target = nil
                    hudDirty = true
                end
            end),
        }
    end
end

---------------------------------------------------------------------------
-- module : FakeLag
---------------------------------------------------------------------------

do
    local FakeLag = register({
        name = "FakeLag",
        category = "Combat",
        settings = {
            hold = 6,
            gap = 4,
            maxDist = 1.5,
            combatOnly = true,
            range = 8,
            hitRelease = true,
            serverBox = true,
            settle = 6,
            recover = 2,
        },
        holding = false,
        heldN = 0,
        gapN = 0,
        dropped = 0,
        released = 0,
        setbacks = 0,
        longest = 0,
        why = {},
        tag = function(self)
            return string.format("%d/%d", floor(self.settings.hold), floor(self.settings.gap))
        end,
    })

    local function enemyNear(range)
        local mx, my, mz = localPos()
        local mine = myTeam()
        for _, rec in ipairs(Others.list()) do
            local p = rec.player
            if p and not rec.dead and p:GetAttribute("Spectator") ~= true then
                local team = p:GetAttribute("Team") or 0
                if not (mine ~= 0 and team == mine) and dist3(mx, my, mz, rec.x, rec.y, rec.z) <= range then
                    return true
                end
            end
        end
        return false
    end

    function FakeLag.note(self, st)
        self.sx, self.sy, self.sz = st.x, st.y, st.z
    end

    function FakeLag.release(self, why)
        if self.holding then
            self.holding = false
            self.released = self.released + 1
            self.why[why] = (self.why[why] or 0) + 1
            if self.heldN > self.longest then
                self.longest = self.heldN
            end
        end
        self.heldN, self.gapN = 0, 0
    end

    local function lagBoxParts(self)
        local box = self.box
        if box and box.part.Parent then
            return box
        end
        local part = Instance.new("Part")
        part.Name = "isreal_fakelag"
        part.Anchored = true
        part.CanCollide = false
        part.CanQuery = false
        part.CanTouch = false
        part.CastShadow = false
        part.Material = Enum.Material.SmoothPlastic
        part.Transparency = 0.75
        part.Size = Vector3.new(Physics.HALF_W * 2 * BLOCK, Physics.HEIGHT * BLOCK, Physics.HALF_W * 2 * BLOCK)
        local outline = Instance.new("SelectionBox")
        outline.Adornee = part
        outline.LineThickness = 0.06
        outline.SurfaceTransparency = 1
        outline.Parent = part
        local board = Instance.new("BillboardGui")
        board.Adornee = part
        board.AlwaysOnTop = true
        board.Size = UDim2.fromOffset(220, 20)
        board.StudsOffset = Vector3.new(0, Physics.HEIGHT * BLOCK * 0.5 + 1, 0)
        board.Parent = part
        local label = Instance.new("TextLabel")
        label.BackgroundTransparency = 1
        label.Size = UDim2.fromScale(1, 1)
        label.Font = Enum.Font.GothamBold
        label.TextSize = 13
        label.TextStrokeTransparency = 0.3
        label.Parent = board
        part.Parent = camera
        box = { part = part, outline = outline, label = label }
        self.box = box
        return box
    end

    local function lagBoxHide(self)
        local box = self.box
        if box and box.part.Parent then
            box.part.Transparency = 1
            box.outline.Visible = false
            box.label.Visible = false
        end
    end

    function FakeLag.onDisable(self)
        self:release("off")
        self.flush = nil
        if self.box then
            pcall(function()
                self.box.part:Destroy()
            end)
            self.box = nil
        end
    end

    function FakeLag.onRender(self)
        local fresh = self.srvAt and os.clock() - self.srvAt < 1
        if not (self.enabled and self.settings.serverBox and inGame())
            or LocalPlayer:GetAttribute("Dead") == true then
            lagBoxHide(self)
            return
        end
        local x, y, z, src
        if fresh then
            x, y, z, src = self.srvX, self.srvY, self.srvZ, "SERVER"
        elseif self.sx then
            x, y, z, src = self.sx, self.sy, self.sz, "SENT"
        else
            lagBoxHide(self)
            return
        end
        local box = lagBoxParts(self)
        local colour = self.holding and Color3.fromRGB(255, 70, 70) or Color3.fromRGB(80, 200, 255)
        box.part.CFrame = CFrame.new(x * BLOCK, (y + Physics.HEIGHT * 0.5) * BLOCK, z * BLOCK)
        box.part.Color = colour
        box.part.Transparency = 0.75
        box.outline.Color3 = colour
        box.outline.Visible = true
        local st = Controller.state()
        local d = sqrt((x - st.x) ^ 2 + (y - st.y) ^ 2 + (z - st.z) ^ 2)
        box.label.TextColor3 = colour
        box.label.Visible = true
        box.label.Text = self.holding
            and string.format("%s  HOLD %d  off %.2f", src, self.heldN, d)
            or string.format("%s  off %.2f", src, d)
    end

    function FakeLag.holdCap(self)
        local full = clamp(floor(self.settings.hold), 1, 20)
        local cap = self.cap or full
        local now = os.clock()
        if cap < full and now - (self.capAt or 0) >= clamp(self.settings.recover, 0.5, 10) then
            cap = cap + 1
            self.capAt = now
        end
        self.cap = math.min(cap, full)
        return self.cap
    end

    hookState.fakeLagOnSetback = function(x, y, z)
        local m = hookState.fakeLagMod
        if not (m and alive and m.enabled) then
            return
        end
        m.setbacks = m.setbacks + 1
        m:release("setback")
        m.flush = nil
        m.settleLeft = clamp(floor(m.settings.settle), 0, 40)
        m.cap = math.max(1, (m.cap or clamp(floor(m.settings.hold), 1, 20)) - 2)
        m.capAt = os.clock()
        if type(x) == "number" and type(y) == "number" and type(z) == "number" then
            m.sx, m.sy, m.sz = x, y, z
        end
        hudDirty = true
    end

    hookState.fakeLagMod = FakeLag
    hookState.fakeLagDrop = function(canHold)
        local m = hookState.fakeLagMod
        if not (m and alive and m.enabled) then
            return false
        end
        local s = m.settings
        local st = Controller.state()
        local why
        if not canHold then
            why = "owner"
        elseif (m.settleLeft or 0) > 0 then
            m.settleLeft = m.settleLeft - 1
            why = "settle"
        elseif not inGame() or LocalPlayer:GetAttribute("Dead") == true
            or LocalPlayer:GetAttribute("Spectator") == true then
            why = "state"
        elseif hookState.combatReachBusy and hookState.combatReachBusy() then
            why = "reach"
        elseif s.combatOnly and not enemyNear(clamp(s.range, 2, 32)) then
            why = "idle"
        elseif hookState.moveBudget.used > hookState.BUDGET_OFFSET - clamp(s.maxDist, 0.3, 6) then
            why = "budget"
        end
        if why then
            m:release(why)
            m.flush = nil
            m:note(st)
            return false
        end
        if m.holding then
            m.heldN = m.heldN + 1
            local dx, dy, dz = st.x - (m.sx or st.x), st.y - (m.sy or st.y), st.z - (m.sz or st.z)
            local lim = clamp(s.maxDist, 0.3, 6)
            if m.flush then
                why = "hit"
            elseif m.heldN > math.min(m:holdCap(), clamp(floor(s.hold), 1, 20)) then
                why = "time"
            elseif dx * dx + dy * dy + dz * dz > lim * lim then
                why = "dist"
            end
            if why then
                m.flush = nil
                m:release(why)
                m:note(st)
                return false
            end
            m.dropped = m.dropped + 1
            return true
        end
        m.gapN = m.gapN + 1
        m:note(st)
        if m.gapN >= clamp(floor(s.gap), 1, 20) then
            m.holding = true
            m.heldN = 0
        end
        return false
    end

    if not hookState.fakeLagConns2 then
        hookState.fakeLagConns2 = {
            Remotes.Teleport.OnClientEvent:Connect(function(...)
                local fn = hookState.fakeLagOnSetback
                if fn then
                    pcall(fn, ...)
                end
            end),
        }
    end
    if not hookState.fakeLagSnapConn then
        hookState.fakeLagSnapConn = {
            Remotes.Snapshot.OnClientEvent:Connect(function(b)
                local m = hookState.fakeLagMod
                if not (m and m.enabled) or typeof(b) ~= "buffer" then
                    return
                end
                local id = LocalPlayer.UserId
                for i = 0, buffer.len(b) - 31, 31 do
                    if buffer.readf64(b, i) == id then
                        m.srvX = buffer.readf32(b, i + 8)
                        m.srvY = buffer.readf32(b, i + 12)
                        m.srvZ = buffer.readf32(b, i + 16)
                        m.srvAt = os.clock()
                        return
                    end
                end
            end),
        }
    end
end

---------------------------------------------------------------------------
-- module : RandomStrafe
---------------------------------------------------------------------------

do
    local RandomStrafe = register({
        name = "RandomStrafe",
        category = "Combat",
        settings = {
            range = 5,
            auraOnly = false,
            minTime = 0.15,
            maxTime = 0.45,
            pauseChance = 0.15,
            flipChance = 0.75,
            yieldToKeys = true,
            edgeCheck = true,
        },
        dir = 0,
        untilT = 0,
        flips = 0,
        edgeSaves = 0,
        active = false,
        tag = function(self)
            return self.dir > 0 and "Left" or (self.dir < 0 and "Right" or "Idle")
        end,
    })

    local rng = Random.new()

    local function inFight(self, st)
        if killauraTargetId ~= nil or self.forceFight then
            return true
        end
        if self.settings.auraOnly then
            return false
        end
        local range = clamp(self.settings.range, 1, 12)
        local mine = myTeam()
        for _, rec in ipairs(Others.list()) do
            local p = rec.player
            if p and not rec.dead and p:GetAttribute("Spectator") ~= true then
                local team = p:GetAttribute("Team") or 0
                if not (mine ~= 0 and team == mine)
                    and dist3(st.x, st.y, st.z, rec.x, rec.y, rec.z) <= range then
                    return true
                end
            end
        end
        return false
    end

    local function safeSide(st, dir)
        local yaw = rad(st.yaw or 0)
        local px = st.x + dir * math.cos(yaw)
        local pz = st.z + dir * math.sin(yaw)
        local cx, cy, cz = floor(px), floor(st.y), floor(pz)
        if not (isAir(cx, cy, cz) and isAir(cx, cy + 1, cz)) then
            return false
        end
        for dy = 1, 3 do
            if isSolid(cx, cy - dy, cz) then
                return true
            end
        end
        return false
    end

    function RandomStrafe.pick(self, st)
        local s = self.settings
        local lo = clamp(s.minTime, 0.05, 2)
        local hi = math.max(lo, clamp(s.maxTime, 0.05, 2))
        local nextDir
        if rng:NextNumber() < clamp(s.pauseChance, 0, 1) then
            nextDir = 0
        elseif self.dir == 0 then
            nextDir = rng:NextNumber() < 0.5 and 1 or -1
        elseif rng:NextNumber() < clamp(s.flipChance, 0, 1) then
            nextDir = -self.dir
        else
            nextDir = self.dir
        end
        if nextDir ~= self.dir then
            self.flips = self.flips + 1
        end
        self.dir = nextDir
        self.untilT = os.clock() + rng:NextNumber(lo, hi)
    end

    function RandomStrafe.edit(self, input, st)
        local s = self.settings
        local sc = hookState.scaffold
        if UIState.any() or not inGame() or LocalPlayer:GetAttribute("Dead") == true
            or (sc and sc.enabled and sc.active) or st.fly == true or st.flying == true
            or not inFight(self, st) then
            self.active = false
            self.dir = 0
            return nil
        end
        if s.yieldToKeys and (input.strafe or 0) ~= 0 then
            self.active = false
            return nil
        end
        self.active = true
        local now = os.clock()
        if now >= self.untilT then
            self:pick(st)
        end
        local dir = self.dir
        if dir ~= 0 and s.edgeCheck and not safeSide(st, dir) then
            self.edgeSaves = self.edgeSaves + 1
            if now >= (self.edgeLockT or 0) and safeSide(st, -dir) then
                dir = -dir
                self.dir = dir
                self.untilT = now + clamp(s.minTime, 0.05, 2)
                self.edgeLockT = self.untilT
            else
                dir = 0
                self.dir = 0
            end
        end
        if dir == 0 then
            return nil
        end
        local copy = table.clone(input)
        copy.strafe = dir
        return copy
    end

    function RandomStrafe.onDisable(self)
        self.dir = 0
        self.active = false
    end

    hookState.strafeMod = RandomStrafe
    hookState.strafeEdit = function(input, st)
        local m = RandomStrafe
        if not (alive and m.enabled) then
            return nil
        end
        return m:edit(input, st)
    end

    if not hookState.strafeHooked then
        local inner = Physics.tick
        Physics.tick = function(state, world, input, ...)
            local fn = hookState.strafeEdit
            if fn and type(input) == "table" and state == Controller.state() then
                local ok, copy = pcall(fn, input, state)
                if ok and copy then
                    input = copy
                end
            end
            return inner(state, world, input, ...)
        end
        hookState.strafeHooked = true
    end
end

---------------------------------------------------------------------------
-- module : Dodge
---------------------------------------------------------------------------

do
    local Dodge = register({
        name = "Dodge",
        category = "Combat",
        settings = {
            mode = "Snap",
            range = 7,
            push = 1.5,
            attackPush = 1,
            step = 0.6,
            reaim = 50,
            budget = 6,
            hitReact = true,
            swingReact = true,
            swingRange = 5,
            hitPush = 3,
            hitTime = 0.6,
        },
        offX = 0,
        offZ = 0,
        debt = 0,
        lags = 0,
        pushed = 0,
        tag = function(self)
            return string.format("%s %.1f | %d lag", self.settings.mode, sqrt(self.offX * self.offX + self.offZ * self.offZ), self.lags)
        end,
    })
    Dodge.choices = { mode = { "Snap", "Smooth" } }

    local function nearestEnemy(st, range)
        local mine = myTeam()
        local best, bestD
        for _, rec in ipairs(Others.list()) do
            local p = rec.player
            if p and not rec.dead and p:GetAttribute("Spectator") ~= true then
                local team = p:GetAttribute("Team") or 0
                if not (mine ~= 0 and team == mine) then
                    local d = dist3(st.x, st.y, st.z, rec.x, rec.y, rec.z)
                    if d <= range and (not bestD or d < bestD) then
                        best, bestD = rec, d
                    end
                end
            end
        end
        return best, bestD
    end

    local function spotOk(st, px, pz)
        local cx, cy, cz = floor(px), floor(st.y), floor(pz)
        if not (isAir(cx, cy, cz) and isAir(cx, cy + 1, cz)) then
            return false
        end
        if st.onGround and not isSolid(cx, cy - 1, cz) then
            return false
        end
        return true
    end

    function Dodge.target(self, st, e)
        local s = self.settings
        local ax, az = st.x - e.x, st.z - e.z
        local len = sqrt(ax * ax + az * az)
        if len < 0.05 then
            ax, az, len = 1, 0, 1
        end
        ax, az = ax / len, az / len
        local now = os.clock()
        local reacting = now < (self.reactUntil or 0) and self.reactX ~= nil
        local lx, lz = self.dirX, self.dirZ
        if reacting then
            lx, lz = self.reactX, self.reactZ
        else
            local reaim = math.cos(rad(clamp(s.reaim, 5, 180)))
            if not lx or lx * ax + lz * az < reaim then
                self.dirX, self.dirZ = ax, az
                self.reaims = (self.reaims or 0) + 1
                lx, lz = ax, az
            end
        end
        if killauraTargetId ~= nil then
            self.fightAt = now
        end
        local fighting = now - (self.fightAt or -10) < 1
        local push
        if reacting then
            push = clamp(s.hitPush, 0.5, 4)
        else
            push = fighting and clamp(s.attackPush, 0, 3) or clamp(s.push, 0, 3)
        end
        push = push * (self.scale or 1)
        if push <= 0 then
            return 0, 0
        end
        for _, k in ipairs({ 1, 0.66, 0.33 }) do
            for _, a in ipairs(reacting and { 0, 45, -45, 90, -90 } or { 0, 45, -45 }) do
                local cs, sn = math.cos(rad(a)), math.sin(rad(a))
                local dx, dz = lx * cs - lz * sn, lx * sn + lz * cs
                local px, pz = dx * push * k, dz * push * k
                if spotOk(st, st.x + px, st.z + pz) then
                    return px, pz
                end
            end
        end
        if (self.offX ~= 0 or self.offZ ~= 0) and spotOk(st, st.x + self.offX, st.z + self.offZ) then
            return self.offX, self.offZ
        end
        return 0, 0
    end

    function Dodge.onTick(self)
        local s = self.settings
        local st = Controller.state()
        local fly = hookState.flyMod
        local reach = hookState.reachMod
        local blocked = not inGame()
            or LocalPlayer:GetAttribute("Dead") == true
            or LocalPlayer:GetAttribute("Spectator") == true
            or (fly and fly.enabled)
            or (reach and reach.enabled and reach.target ~= nil)
            or (hookState.combatReachBusy and hookState.combatReachBusy())
            or os.clock() < (self.waitUntil or 0)
        self.debt = max(0, self.debt - 0.25)
        self.scale = math.min(1, (self.scale or 1) + 0.005)
        local wantX, wantZ = 0, 0
        if not blocked then
            local e = nearestEnemy(st, clamp(s.range, 2, 16))
            if not e and os.clock() < (self.reactUntil or 0) and self.reactX then
                e = { x = st.x - self.reactX, z = st.z - self.reactZ }
            end
            if e then
                wantX, wantZ = self:target(st, e)
            else
                self.dirX, self.dirZ = nil, nil
            end
        else
            self.dirX, self.dirZ = nil, nil
        end
        local dx, dz = wantX - self.offX, wantZ - self.offZ
        local d = sqrt(dx * dx + dz * dz)
        if d > 0.0001 then
            local outward = wantX * wantX + wantZ * wantZ > self.offX * self.offX + self.offZ * self.offZ
            local lim = (s.mode == "Snap" or os.clock() < (self.reactUntil or 0)) and 4 or clamp(s.step, 0.05, 1.5)
            lim = math.min(lim, hookState.offsetAllowance())
            if outward then
                lim = math.min(lim, max(0, clamp(s.budget, 1, 12) - self.debt))
            end
            local k = d > lim and lim / d or 1
            local mx, mz = dx * k, dz * k
            self.offX, self.offZ = self.offX + mx, self.offZ + mz
            hookState.spendOffset(sqrt(mx * mx + mz * mz))
            if outward then
                self.debt = self.debt + sqrt(mx * mx + mz * mz)
            end
            if s.mode == "Snap" and k == 1 then
                self.snaps = (self.snaps or 0) + 1
            end
        end
        if self.offX * self.offX + self.offZ * self.offZ > 0.01 then
            self.pushed = self.pushed + 1
        end
    end

    function Dodge.onDisable(self)
        self.offX, self.offZ = 0, 0
        self.dirX, self.dirZ = nil, nil
        self.reactUntil, self.reactX, self.reactZ = nil, nil, nil
    end

    function Dodge.react(self, rec, why)
        local s = self.settings
        if not (self.enabled and alive and s.hitReact) or not inGame()
            or LocalPlayer:GetAttribute("Dead") == true then
            return
        end
        local st = Controller.state()
        if not rec then
            rec = nearestEnemy(st, clamp(s.range, 2, 16))
        end
        if not rec then
            return
        end
        local ax, az = st.x - rec.x, st.z - rec.z
        local len = sqrt(ax * ax + az * az)
        if len < 0.05 then
            ax, az, len = 1, 0, 1
        end
        self.reactX, self.reactZ = ax / len, az / len
        self.dirX, self.dirZ = self.reactX, self.reactZ
        self.reactUntil = os.clock() + clamp(s.hitTime, 0.1, 3)
        self.reacts = (self.reacts or 0) + 1
        self.reactWhy = why
    end

    hookState.dodgeAnimFn = function(id, kind)
        if kind == "crit" then
            local ka = Modules.KillAura
            if ka and ka.target and ka.target.id == id then
                ka.critsSeen = (ka.critsSeen or 0) + 1
            end
        end
        local m = hookState.dodgeMod
        if kind ~= "swing" or not (m and alive and m.enabled and m.settings.swingReact) then
            return
        end
        local mine = myTeam()
        for _, rec in ipairs(Others.list()) do
            if rec.id == id then
                local p = rec.player
                if not p or rec.dead or p:GetAttribute("Spectator") == true then
                    return
                end
                local team = p:GetAttribute("Team") or 0
                if mine ~= 0 and team == mine then
                    return
                end
                local st = Controller.state()
                if dist3(st.x, st.y, st.z, rec.x, rec.y, rec.z) <= clamp(m.settings.swingRange, 1, 10) then
                    m:react(rec, "swing")
                end
                return
            end
        end
    end

    hookState.dodgeHurtFn = function()
        local m = hookState.dodgeMod
        local hp = LocalPlayer:GetAttribute("Health") or 0
        local last = m and m.lastHp
        if m then
            m.lastHp = hp
        end
        if m and last and hp < last then
            m:react(nil, "hit")
        end
    end

    if not hookState.dodgeEventHooked then
        local orig = Others.event
        Others.event = function(id, kind, ...)
            local fn = hookState.dodgeAnimFn
            if fn then
                pcall(fn, id, kind)
            end
            return orig(id, kind, ...)
        end
        hookState.dodgeEventHooked = true
    end

    if not hookState.dodgeHurtConn then
        hookState.dodgeHurtConn = LocalPlayer:GetAttributeChangedSignal("Health"):Connect(function()
            local fn = hookState.dodgeHurtFn
            if fn then
                pcall(fn)
            end
        end)
    end

    hookState.dodgeMod = Dodge

    hookState.dodgeOnSetback = function()
        local m = hookState.dodgeMod
        if not (m and alive and m.enabled) then
            return
        end
        m.lags = m.lags + 1
        m.offX, m.offZ = 0, 0
        m.debt = 0
        m.scale = math.max(0.3, (m.scale or 1) * 0.6)
        m.waitUntil = os.clock() + 0.4
    end

    if not hookState.dodgeConns2 then
        hookState.dodgeConns2 = {
            Remotes.Teleport.OnClientEvent:Connect(function(...)
                local fn = hookState.dodgeOnSetback
                if fn then
                    pcall(fn, ...)
                end
            end),
        }
    end
end

---------------------------------------------------------------------------
-- module : HighJump
---------------------------------------------------------------------------

do
    local HighJump = register({
        name = "HighJump",
        category = "Movement",
        settings = {
            mode = "Jump",
            velocity = 1.3,
            hold = 2,
            fallBudget = 2.5,
            kbMin = 0.02,
            kbVelocity = 1.3,
            kbHold = 2,
            fireball = true,
            fbDist = 0,
            fbCooldown = 1.5,
            fbBuy = true,
            fbKeep = 2,
            water = true,
            waterBuy = true,
            waterReach = 6.5,
        },
        jumps = 0,
        kbJumps = 0,
        held = 0,
        tag = function(self)
            if self.settings.mode == "Velocity" then
                return string.format("Velocity %d", self.kbJumps or 0)
            end
            local h = self.settings.hold or 1
            return h > 1 and string.format("%.1f x%d", self.settings.velocity, h) or string.format("%.1f", self.settings.velocity)
        end,
    })

    hookState.highJumpMod = HighJump
    HighJump.choices = { mode = { "Jump", "Velocity" } }

    hookState.highJumpKbFn = function(x, y, z, add)
        local hj = HighJump
        if not (alive and hj.enabled and hj.settings.mode == "Velocity") or type(y) ~= "number" then
            return
        end
        hj.kbSeen = (hj.kbSeen or 0) + 1
        hj.kbLastY = y
        if y >= clamp(hj.settings.kbMin, 0, 2) then
            hj.kbPending = os.clock()
        end
    end

    function HighJump.fbSlot(self)
        for i = 1, 9 do
            local sl = Inv.slots[i]
            if sl and sl.key == "fireball" then
                return i
            end
        end
        return nil
    end

    function HighJump.buyTick(self, st, now, key, keep)
        if self.buyBusy or now < (self.buyNext or 0) or not inGame() then
            return
        end
        local count, loose, hot = 0, nil, nil
        for i = 1, 45 do
            local sl = Inv.slots[i]
            if sl and sl.key == key then
                count = count + (sl.count or 1)
                if i > 9 then
                    loose = loose or i
                else
                    hot = i
                end
            end
        end
        if loose and not hot then
            local free = 9
            for i = 9, 1, -1 do
                if not Inv.slots[i] then
                    free = i
                    break
                end
            end
            self.buyNext = now + 0.4
            task.spawn(function()
                pcall(setthreadidentity, 2)
                pcall(Inv.click, "swap", loose, free)
            end)
            return
        end
        if count >= clamp(floor(keep), 1, 16) then
            return
        end
        self.shopMod = self.shopMod or need(Shared, "Shop")
        local def = self.shopMod.ITEMS[key]
        if not def then
            return
        end
        if self.villagers == nil then
            local okV, V = pcall(require, ClientFolder:FindFirstChild("Villagers"))
            self.villagers = okV and V or false
        end
        if not self.villagers then
            return
        end
        local near
        for _, e in ipairs(self.villagers.entities()) do
            if e.kind == "shop" and e.x and sqrt((e.x - st.x) ^ 2 + (e.z - st.z) ^ 2) <= 7 then
                near = true
                break
            end
        end
        local match = Subject.match
        local prices = (Teams.MODES[match and match:GetAttribute("Mode") or "solo"] or Teams.MODES.solo).prices
        local cur, amt = self.shopMod.price(def, prices)
        if not near then
            local rb = hookState.remoteBuyMod
            if rb and rb.settings.auto and amt then
                local have = 0
                for i = 1, 45 do
                    local sl = Inv.slots[i]
                    if sl and sl.key == cur then
                        have = have + (sl.count or 1)
                    end
                end
                if have >= amt then
                    rb:request(def.id, 1)
                    self.buyNext = now + 2
                end
            end
            return
        end
        local have = 0
        for i = 1, 45 do
            local sl = Inv.slots[i]
            if sl and sl.key == cur then
                have = have + (sl.count or 1)
            end
        end
        if not amt or have < amt then
            return
        end
        self.buyBusy = true
        self.buyNext = now + 0.4
        task.spawn(function()
            pcall(setthreadidentity, 2)
            pcall(Inv.act, "buy", def.id)
            self.bought = (self.bought or 0) + 1
            task.wait(0.3)
            self.buyBusy = false
        end)
    end

    function HighJump.waterSlot(self)
        for i = 1, 9 do
            local sl = Inv.slots[i]
            if sl and sl.key == "water_bucket" then
                return i
            end
        end
        return nil
    end

    function HighJump.waterTick(self, st, now)
        local s = self.settings
        local slot = s.water and self:waterSlot() or nil
        self.waterArmed = slot ~= nil
        if st.onGround or not hookState.highJumpAir then
            self.waterDone, self.airPeak = nil, nil
            if st.onGround and self.waterRestore then
                if Inv.sel ~= self.waterRestore then
                    pcall(Inv.select, self.waterRestore)
                end
                self.waterRestore = nil
            end
            return
        end
        self.airPeak = max(self.airPeak or st.y, st.y)
        if not slot or self.waterDone or (st.my or 0) >= 0 then
            return
        end
        local fx, fz = floor(st.x), floor(st.z)
        local g
        for y = floor(st.y) - 1, max(floor(st.y) - 96, 0), -1 do
            if isSolid(fx, y, fz) then
                g = y
                break
            end
        end
        if not g then
            return
        end
        local top = g + 1
        if self.airPeak - top <= 3 then
            return
        end
        local above = st.y - top
        if above > 14 then
            return
        end
        Aim.request(st.yaw, 90, 9)
        local p = Aim.pending
        if p and p.priority == 9 then
            p.hjWater = true
        end
        local last = Aim.last
        if above < 1 or above + Physics.EYE > clamp(s.waterReach, 2, 7.5) or not (last and last.hjWater) then
            return
        end
        if not isAir(fx, top, fz) then
            return
        end
        if Inv.sel ~= slot then
            if not self.waterRestore then
                self.waterRestore = Inv.sel
            end
            pcall(Inv.select, slot)
        end
        local def = Items.defs.water_bucket
        local ok, placed = pcall(Scaffold.place, Scaffold, fx, top, fz, fx, g, fz, 0, 1, 0, def)
        self.waterLast = string.format("above %.2f my %.2f ok %s placed %s", above, st.my or 0, tostring(ok), tostring(placed))
        if ok and placed then
            self.waterDone = true
            self.waterUses = (self.waterUses or 0) + 1
        else
            self.waterFails = (self.waterFails or 0) + 1
        end
    end

    function HighJump.fbTick(self, st, now)
        if self.fbStage == "aim" then
            local fd = clamp(self.settings.fbDist or 0, 0, 1.9)
            if fd > 0.05 then
                local r = rad(st.yaw or 0)
                local along = (st.mx or 0) * -math.sin(r) + (st.mz or 0) * math.cos(r)
                fd = clamp(fd + along * 7, 0.2, 1.9)
            end
            Aim.request(st.yaw, fd > 0.05 and deg(atan2(Physics.EYE, fd)) or 90, 9)
            local p = Aim.pending
            if p and p.priority == 9 then
                p.hjFireball = true
            end
            local last = Aim.last
            if last and last.hjFireball then
                local slot = self.fbSlotN
                self.fbStage = nil
                self.fbAt = now
                self.fbThrows = (self.fbThrows or 0) + 1
                local prev = Inv.sel
                task.spawn(function()
                    pcall(setthreadidentity, 2)
                    if Inv.sel ~= slot then
                        pcall(Inv.select, slot)
                    end
                    local ok, seq = pcall(Inv.act, "launch", slot)
                    if ok and seq then
                        pcall(Inv.predictTake, seq, slot, 1)
                    end
                    if prev and prev ~= slot then
                        pcall(Inv.select, prev)
                    end
                end)
            elseif now - (self.fbStageAt or now) > 0.6 then
                self.fbStage = nil
                self.fbAt = now
                self.fbFails = (self.fbFails or 0) + 1
            end
        end
    end

    function HighJump.kbLaunch(self, st)
        self.kbPending = nil
        st.my = max(st.my or 0, clamp(self.settings.kbVelocity, 0.42, 20))
        hookState.highJumpAir = true
        self.peakY, self.sentY, self.holding = nil, nil, nil
        self.holdLeft = clamp(floor(self.settings.kbHold or 1), 1, 20) - 1
        self.holdVel = self.settings.kbVelocity
        local nf = hookState.nofallMod
        if nf then
            nf.held = 0
        end
        self.kbJumps = self.kbJumps + 1
        self.jumps = self.jumps + 1
        hudDirty = true
    end

    function HighJump.onEnable(self)
        self.wasGround = nil
        self.kbPending = nil
        self.fbStage = nil
        hookState.highJumpAir = nil
    end

    function HighJump.onDisable(self)
        hookState.highJumpAir = nil
    end

    function HighJump.onTick(self)
        local st = Controller.state()
        local fly = Modules.Fly
        if fly and fly.enabled then
            self.wasGround = st.onGround
            return
        end
        local now = os.clock()
        local velMode = self.settings.mode == "Velocity"
        if self.settings.water and self.settings.waterBuy and not self.buyBusy then
            self:buyTick(st, now, "water_bucket", 1)
        end
        self:waterTick(st, now)
        if velMode then
            if self.settings.fireball and self.settings.fbBuy then
                self:buyTick(st, now, "fireball", self.settings.fbKeep)
            end
            self:fbTick(st, now)
            if self.kbPending and now - self.kbPending > 0.3 then
                self.kbPending = nil
            end
        end
        if velMode and self.kbPending and LocalPlayer:GetAttribute("Dead") ~= true and not hookState.spiderAir then
            self:kbLaunch(st)
        elseif (self.holdLeft or 0) > 0 then
            if st.onGround or LocalPlayer:GetAttribute("Dead") == true then
                self.holdLeft = 0
            else
                st.my = clamp(self.holdVel or self.settings.velocity, 0.42, 20)
                self.holdLeft = self.holdLeft - 1
            end
        elseif velMode then
            if self.settings.fireball and self.wasGround and not st.onGround and (st.my or 0) > 0.2
                and not self.fbStage and now - (self.fbAt or 0) >= clamp(self.settings.fbCooldown, 0.5, 10)
                and LocalPlayer:GetAttribute("Dead") ~= true then
                local slot = self:fbSlot()
                if slot then
                    self.fbStage, self.fbSlotN, self.fbStageAt = "aim", slot, now
                end
            end
        elseif self.wasGround and not st.onGround and (st.my or 0) > 0.2 and not hookState.spiderAir
            and LocalPlayer:GetAttribute("Dead") ~= true then
            st.my = clamp(self.settings.velocity, 0.42, 20)
            hookState.highJumpAir = true
            self.peakY, self.sentY, self.holding = nil, nil, nil
            self.holdVel = self.settings.velocity
            self.holdLeft = clamp(floor(self.settings.hold or 1), 1, 20) - 1
            local nf = hookState.nofallMod
            if nf then
                nf.held = 0
            end
            self.jumps = self.jumps + 1
            hudDirty = true
        end
        if st.onGround then
            hookState.highJumpAir = nil
        end
        self.wasGround = st.onGround
    end
end

---------------------------------------------------------------------------
-- module : KeepSprint
---------------------------------------------------------------------------

do
    local KeepSprint = register({
        name = "KeepSprint",
        category = "Movement",
        settings = {
            onHit = true,
        },
        tag = function(self)
            return "Always"
        end,
    })

    hookState.sprintInputFn = function(state, input)
        if not (alive and KeepSprint.enabled) or type(input) ~= "table" or state ~= Controller.state() then
            return input
        end
        if (input.forward or 0) > 0 and not input.sneak and not input.sprintKey then
            input = table.clone(input)
            input.sprintKey = true
        end
        return input
    end

    hookState.sprintHitFn = function(orig, power, ...)
        if alive and KeepSprint.enabled and KeepSprint.settings.onHit then
            return
        end
        return orig(power, ...)
    end

    if not hookState.sprintTickHooked then
        local inner = Physics.tick
        Physics.tick = function(state, world, input, ...)
            local fn = hookState.sprintInputFn
            if fn then
                local ok, res = pcall(fn, state, input)
                if ok then
                    input = res
                end
            end
            return inner(state, world, input, ...)
        end
        local hitInner = Controller.onHit
        Controller.onHit = function(power, ...)
            local fn = hookState.sprintHitFn
            if fn then
                return fn(hitInner, power, ...)
            end
            return hitInner(power, ...)
        end
        hookState.sprintTickHooked = true
    end
end

do
    local Gravity = register({
        name = "Gravity",
        category = "Movement",
        settings = {
            factor = 0.5,
        },
        tag = function(self)
            return string.format("x%.2f", self.settings.factor)
        end,
    })

    function Gravity.install(self)
        hookState.gravity = { enabled = false }
        hookState.gravity2 = Gravity
        hookState.gravityFn = function(state, world)
            local g = hookState.gravity2
            if g and g.enabled and not hookState.spiderAir and state == Controller.state() and not state.onGround
                and not state.inWater and not state.flying and not state.fly then
                local fm = hookState.flyMod
                if not (fm and fm.enabled) then
                    local ok, id = pcall(world.get, world, floor(state.x), floor(state.y), floor(state.z))
                    local def = ok and id and world.blocks[id]
                    if not (def and def.climbable) then
                        state.my = state.my + 0.08 * (1 - clamp(g.settings.factor, 0.1, 3)) * 0.98
                    end
                end
            end
        end
        if hookState.gravityHooked2 then
            return
        end
        local inner = Physics.tick
        Physics.tick = function(state, world, ...)
            local r = table.pack(inner(state, world, ...))
            local fn = hookState.gravityFn
            if fn then
                pcall(fn, state, world)
            end
            return table.unpack(r, 1, r.n)
        end
        hookState.gravityHooked2 = true
    end

    function Gravity.onEnable(self)
        self:install()
    end
end

do
    local AutoUpgrade = register({
        name = "AutoUpgrade",
        category = "World",
        settings = {
            sword = true,
            armor = true,
            sharp = true,
            prot = true,
            skipTiers = true,
            range = 7,
            gap = 0.3,
        },
        tag = function(self)
            return self.status
        end,
    })

    local Shop = need(Shared, "Shop")
    local Upgrades = need(Shared, "Upgrades")
    local Villagers = need(ClientFolder, "Villagers")
    local SWORDS = { wood_sword = 0, stone_sword = 1, iron_sword = 2, diamond_sword = 3 }
    local SWORD_ITEMS = { "diamond_sword", "iron_sword", "stone_sword" }
    local ARMOR_ITEMS = { "diamond_armor", "iron_armor", "chain_armor" }

    local function priceMode()
        local match = Subject.match
        local mode = match and match:GetAttribute("Mode") or "solo"
        return (Teams.MODES[mode] or Teams.MODES.solo).prices
    end

    local function count(key)
        local n = 0
        for i = 1, 45 do
            local sl = Inv.slots[i]
            if sl and sl.key == key then
                n += sl.count or 1
            end
        end
        return n
    end

    local function swordTier()
        local best = -1
        for i = 1, 45 do
            local sl = Inv.slots[i]
            local t = sl and SWORDS[sl.key]
            if t and t > best then
                best = t
            end
        end
        return best
    end

    local function upTier(id)
        local match = Subject.match
        return match and match:GetAttribute("Up" .. myTeam() .. "_" .. id) or 0
    end

    local function nearKind(kind)
        local st = Controller.state()
        local best
        for _, e in ipairs(Villagers.entities()) do
            if e.kind == kind and e.x then
                local d = sqrt((e.x - st.x) ^ 2 + (e.z - st.z) ^ 2)
                if not best or d < best then
                    best = d
                end
            end
        end
        return best
    end

    function AutoUpgrade.pick(self)
        local s = self.settings
        local mode = priceMode()
        local range = clamp(s.range, 1, 8)
        local shopD = nearKind("shop")
        if shopD and shopD <= range then
            if s.armor then
                local have = LocalPlayer:GetAttribute("ArmorTier") or -1
                for _, id in ipairs(ARMOR_ITEMS) do
                    local def = Shop.ITEMS[id]
                    if def and def.armor > have then
                        local cur, amt = Shop.price(def, mode)
                        if amt and count(cur) >= amt then
                            return "buy", id, cur, amt, function()
                                return (LocalPlayer:GetAttribute("ArmorTier") or -1) >= def.armor
                            end
                        end
                        if not s.skipTiers and def.armor == have + 1 then
                            break
                        end
                    end
                end
            end
            if s.sword then
                local have = swordTier()
                for _, id in ipairs(SWORD_ITEMS) do
                    local def = Shop.ITEMS[id]
                    local tier = SWORDS[id]
                    if def and tier > have then
                        local cur, amt = Shop.price(def, mode)
                        if amt and count(cur) >= amt then
                            return "buy", id, cur, amt, function()
                                return swordTier() >= tier
                            end
                        end
                        if not s.skipTiers and tier == have + 1 then
                            break
                        end
                    end
                end
            end
        end
        local upD = nearKind("upgrades")
        if upD and upD <= range then
            for _, it in ipairs(Upgrades.LIST) do
                if (it.id == "sharp" and s.sharp) or (it.id == "prot" and s.prot) then
                    local tier = upTier(it.id)
                    local cost = Upgrades.price(it, tier, mode)
                    if cost and count("diamond") >= cost then
                        return "upgrade", it.id, "diamond", cost, function()
                            return upTier(it.id) > tier
                        end
                    end
                end
            end
        end
        return nil
    end

    function AutoUpgrade.onTick(self)
        if self.busy or os.clock() < (self.nextAt or 0) then
            return
        end
        if not inGame() then
            self.status = nil
            return
        end
        local action, id, cur, amt, done = self:pick()
        if not action then
            return
        end
        self.busy = true
        local before = count(cur)
        task.spawn(function()
            pcall(setthreadidentity, 2)
            local ok = pcall(Inv.act, action, id)
            local t0, bought = os.clock(), false
            while ok and os.clock() - t0 < 1.2 do
                task.wait(0.05)
                if done() or count(cur) < before then
                    bought = true
                    break
                end
            end
            if bought then
                self.bought = (self.bought or 0) + 1
                self.status = id
                self.nextAt = os.clock() + clamp(self.settings.gap, 0.1, 2)
            else
                self.refused = (self.refused or 0) + 1
                self.status = id .. " refused"
                self.nextAt = os.clock() + 2
            end
            self.last = string.format("%s %s %d %s", action, id, amt, cur)
            hudDirty = true
            self.busy = false
        end)
    end

    function AutoUpgrade.onDisable(self)
        self.busy = false
        self.status = nil
    end

    hookState.autoUpgradeMod = AutoUpgrade
end

do
    local InvManager = register({
        name = "InvManager",
        category = "World",
        settings = {
            mode = "OpenInv",
            swords = true,
            bows = true,
            gap = 0.25,
            delay = 0.5,
            swordSlot = 1,
            blockSlot = 2,
            bowSlot = 0,
            pickSlot = 0,
            axeSlot = 0,
        },
        tag = function(self)
            return self.settings.mode
        end,
    })
    InvManager.choices = { mode = { "OpenInv", "Always" } }

    function InvManager.invOpen(self)
        local ok, list = pcall(UIState.list)
        if not ok or type(list) ~= "string" then
            return false
        end
        local open = false
        for name in string.gmatch(list, "[^,%s]+") do
            if name == "container" then
                open = UIState.detail == "Inventory"
            elseif name ~= "pointer" then
                return false
            end
        end
        return open
    end

    local Shop = need(Shared, "Shop")
    local SWORD_TIER = { wood_sword = 0, stone_sword = 1, gold_sword = 1, iron_sword = 2, diamond_sword = 3 }

    local function enchSum(sl)
        local n = 0
        if type(sl.ench) == "table" then
            for _, lv in pairs(sl.ench) do
                if type(lv) == "number" then
                    n += lv
                end
            end
        end
        return n
    end

    local function groupOf(key)
        if SWORD_TIER[key] then
            return "swords", SWORD_TIER[key]
        elseif key == "bow" then
            return "bows", 0
        end
        return nil
    end

    function InvManager.junk(self)
        local s = self.settings
        local best = {}
        for i = 1, 36 do
            local sl = Inv.slots[i]
            local g, tier
            if sl then
                g, tier = groupOf(sl.key)
            end
            if g and s[g] and not Shop.LOCKED[sl.key] then
                local score = tier * 100 + enchSum(sl)
                local b = best[g]
                if not b or score > b.score or (score == b.score and i == Inv.sel) then
                    best[g] = { slot = i, score = score }
                end
            end
        end
        for i = 1, 36 do
            local sl = Inv.slots[i]
            local g = sl and groupOf(sl.key)
            if g and s[g] and best[g] and best[g].slot ~= i and not Shop.LOCKED[sl.key] then
                return i, sl.key
            end
        end
        return nil
    end

    local BLOCKS = { hardened_clay = true, glass = true, end_stone = true, planks = true, obsidian = true }

    local function scoreOf(sl, kind)
        local k = sl.key
        if kind == "sword" and SWORD_TIER[k] then
            return SWORD_TIER[k] * 100 + enchSum(sl)
        elseif kind == "bow" and k == "bow" then
            return enchSum(sl)
        elseif kind == "pick" and string.find(k, "_pickaxe$") then
            return enchSum(sl)
        elseif kind == "axe" and string.find(k, "_axe$") then
            return enchSum(sl)
        elseif kind == "block" and (string.find(k, "wool$") or BLOCKS[k]) then
            return sl.count or 1
        end
        return nil
    end

    local function bestOf(kind)
        local best, bestScore
        for i = 1, 36 do
            local sl = Inv.slots[i]
            if sl then
                local score = scoreOf(sl, kind)
                if score and (not bestScore or score > bestScore) then
                    best, bestScore = i, score
                end
            end
        end
        return best
    end

    local SORT_RULES = { { "sword", "swordSlot" }, { "block", "blockSlot" }, { "bow", "bowSlot" }, { "pick", "pickSlot" }, { "axe", "axeSlot" } }

    function InvManager.sortMove(self)
        local s = self.settings
        local taken = {}
        for _, r in ipairs(SORT_RULES) do
            local target = math.floor(tonumber(s[r[2]]) or 0)
            if target >= 1 and target <= 9 and not taken[target] then
                local cur = Inv.slots[target]
                local from = bestOf(r[1])
                if from and r[1] ~= "sword" and cur and scoreOf(cur, r[1]) then
                    from = target
                end
                if from then
                    taken[target] = true
                    if from ~= target and not taken[from] then
                        return from, target, Inv.slots[from].key
                    end
                    taken[from] = true
                end
            end
        end
        return nil
    end

    function InvManager.onTick(self)
        if self.busy or os.clock() < (self.nextAt or 0) then
            return
        end
        if not inGame() or Inv.cursor then
            self.changedAt = nil
            return
        end
        if self.settings.mode == "OpenInv" and not self:invOpen() then
            self.changedAt = nil
            self.waitInv = true
            return
        end
        self.waitInv = false
        local slot, key = self:junk()
        if not slot then
            local from, to, skey = self:sortMove()
            if not from then
                self.changedAt = nil
                return
            end
            self.changedAt = self.changedAt or os.clock()
            if os.clock() - self.changedAt < clamp(self.settings.delay, 0, 3) then
                return
            end
            self.busy = true
            task.spawn(function()
                pcall(setthreadidentity, 2)
                local follow = Inv.sel == from
                local ok = pcall(Inv.click, "swap", from, to)
                if ok and follow then
                    pcall(Inv.select, to)
                end
                task.wait(0.4)
                local sl = Inv.slots[to]
                if ok and sl and sl.key == skey then
                    self.sorted = (self.sorted or 0) + 1
                    self.nextAt = os.clock() + clamp(self.settings.gap, 0.05, 2)
                else
                    self.refused = (self.refused or 0) + 1
                    self.nextAt = os.clock() + 2
                end
                hudDirty = true
                self.busy = false
            end)
            return
        end
        self.changedAt = self.changedAt or os.clock()
        if os.clock() - self.changedAt < clamp(self.settings.delay, 0, 3) then
            return
        end
        self.busy = true
        task.spawn(function()
            pcall(setthreadidentity, 2)
            local ok = pcall(Inv.click, "throw", slot, true)
            local t0, gone = os.clock(), false
            while ok and os.clock() - t0 < 1 do
                task.wait(0.1)
                local sl = Inv.slots[slot]
                if not sl or sl.key ~= key then
                    gone = true
                    break
                end
            end
            task.wait(0.3)
            local sl = Inv.slots[slot]
            if gone and not (sl and sl.key == key) then
                self.dropped = (self.dropped or 0) + 1
                self.last = key
                self.nextAt = os.clock() + clamp(self.settings.gap, 0.05, 2)
            else
                self.refused = (self.refused or 0) + 1
                self.nextAt = os.clock() + 2
            end
            hudDirty = true
            self.busy = false
        end)
    end

    function InvManager.onDisable(self)
        self.busy = false
        self.changedAt = nil
    end

    hookState.invManageMod = InvManager
end

do
    local Keystrokes = register({
        name = "Keystrokes",
        category = "Visual",
        settings = {
            x = 0.02,
            y = 0.55,
            size = 34,
            mouse = true,
            space = true,
            cps = true,
            color = Color3.fromRGB(96, 165, 250),
        },
    })

    local KEYS = {
        { "W", Enum.KeyCode.W, 1, 0, 1 },
        { "A", Enum.KeyCode.A, 0, 1, 1 },
        { "S", Enum.KeyCode.S, 1, 1, 1 },
        { "D", Enum.KeyCode.D, 2, 1, 1 },
    }

    hookState.keysClicks = hookState.keysClicks or { [1] = {}, [2] = {} }
    if not hookState.keysConn then
        hookState.keysConn = UserInputService.InputBegan:Connect(function(input)
            local fn = hookState.keysFn
            if fn then
                pcall(fn, input)
            end
        end)
    end
    hookState.keysFn = function(input)
        local list
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            list = hookState.keysClicks[1]
        elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
            list = hookState.keysClicks[2]
        end
        if list then
            list[#list + 1] = os.clock()
            if #list > 64 then
                table.remove(list, 1)
            end
        end
    end

    local function cps(list)
        local now, n = os.clock(), 0
        for i = #list, 1, -1 do
            if now - list[i] <= 1 then
                n += 1
            else
                break
            end
        end
        return n
    end

    function Keystrokes.box(self, parent)
        local f = Instance.new("Frame")
        f.BorderSizePixel = 0
        f.BackgroundColor3 = Color3.fromRGB(18, 18, 22)
        f.BackgroundTransparency = 0.35
        local c = Instance.new("UICorner")
        c.CornerRadius = UDim.new(0, 6)
        c.Parent = f
        local t = Instance.new("TextLabel")
        t.BackgroundTransparency = 1
        t.Size = UDim2.fromScale(1, 1)
        t.Font = Theme.font
        t.TextColor3 = Color3.new(1, 1, 1)
        t.TextScaled = false
        t.Parent = f
        f.Parent = parent
        return f, t
    end

    function Keystrokes.build(self)
        local root = Instance.new("Frame")
        root.Name = "isreal_keys"
        root.BackgroundTransparency = 1
        root.Parent = gui
        self.ui = { root = root, keys = {} }
        for _, k in ipairs(KEYS) do
            local f, t = self:box(root)
            t.Text = k[1]
            self.ui.keys[#self.ui.keys + 1] = { f = f, t = t, code = k[2], cx = k[3], cy = k[4], w = k[5] }
        end
        local l, lt = self:box(root)
        local r, rt = self:box(root)
        local sp, spt = self:box(root)
        spt.Text = "_____"
        self.ui.lmb, self.ui.lmbT = l, lt
        self.ui.rmb, self.ui.rmbT = r, rt
        self.ui.space, self.ui.spaceT = sp, spt
    end

    function Keystrokes.onRender(self)
        local s = self.settings
        if not (self.ui and self.ui.root.Parent) then
            self:build()
        end
        local ui = self.ui
        local vp = camera.ViewportSize
        local sz = clamp(s.size, 18, 80)
        local gap = max(2, floor(sz * 0.09))
        local fill = Color3.fromRGB(18, 18, 22)
        local typing = UserInputService:GetFocusedTextBox() ~= nil
        local rows = 2
        ui.root.Position = UDim2.fromOffset(floor(clamp(s.x, 0, 1) * vp.X), floor(clamp(s.y, 0, 1) * vp.Y))
        local function paint(f, t, on)
            local want = on and s.color or fill
            if f.BackgroundColor3 ~= want then
                f.BackgroundColor3 = want
            end
            f.BackgroundTransparency = on and 0.15 or 0.35
            t.TextColor3 = on and Color3.new(0, 0, 0) or Color3.new(1, 1, 1)
        end
        for _, k in ipairs(ui.keys) do
            k.f.Size = UDim2.fromOffset(sz, sz)
            k.f.Position = UDim2.fromOffset(k.cx * (sz + gap), k.cy * (sz + gap))
            k.t.TextSize = floor(sz * 0.45)
            paint(k.f, k.t, not typing and UserInputService:IsKeyDown(k.code))
        end
        local full = 3 * sz + 2 * gap
        local half = (full - gap) / 2
        ui.lmb.Visible, ui.rmb.Visible = s.mouse, s.mouse
        if s.mouse then
            local y = rows * (sz + gap)
            ui.lmb.Size = UDim2.fromOffset(half, sz)
            ui.lmb.Position = UDim2.fromOffset(0, y)
            ui.rmb.Size = UDim2.fromOffset(half, sz)
            ui.rmb.Position = UDim2.fromOffset(half + gap, y)
            local small = floor(sz * 0.32)
            ui.lmbT.TextSize, ui.rmbT.TextSize = small, small
            ui.lmbT.Text = s.cps and ("LMB\n" .. cps(hookState.keysClicks[1]) .. " CPS") or "LMB"
            ui.rmbT.Text = s.cps and ("RMB\n" .. cps(hookState.keysClicks[2]) .. " CPS") or "RMB"
            paint(ui.lmb, ui.lmbT, UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1))
            paint(ui.rmb, ui.rmbT, UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2))
            rows += 1
        end
        ui.space.Visible = s.space
        if s.space then
            ui.space.Size = UDim2.fromOffset(full, floor(sz * 0.6))
            ui.space.Position = UDim2.fromOffset(0, rows * (sz + gap))
            ui.spaceT.TextSize = floor(sz * 0.3)
            paint(ui.space, ui.spaceT, not typing and UserInputService:IsKeyDown(Enum.KeyCode.Space))
        end
        local h = rows * (sz + gap) + (s.space and floor(sz * 0.6) or -gap)
        ui.root.Size = UDim2.fromOffset(full, h)
    end

    function Keystrokes.onDisable(self)
        if self.ui then
            self.ui.root:Destroy()
            self.ui = nil
        end
    end
end

do
    local ChinaHat = register({
        name = "ChinaHat",
        category = "Visual",
        settings = {
            others = false,
            enemiesOnly = true,
            radius = 1.1,
            height = 0.55,
            transparency = 0.35,
            segments = 20,
            rainbow = false,
            hideFirstPerson = true,
            color = Color3.fromRGB(96, 165, 250),
        },
    })

    local function headOf(body)
        local parts = body and body.parts
        local head = parts and parts[1]
        if head and head.Parent then
            return head
        end
        return nil
    end

    local function tri(a, b, c)
        local ab, ac, bc = b - a, c - a, c - b
        local abd, acd, bcd = ab:Dot(ab), ac:Dot(ac), bc:Dot(bc)
        if abd > acd and abd > bcd then
            c, a = a, c
        elseif acd > bcd and acd > abd then
            a, b = b, a
        end
        ab, ac, bc = b - a, c - a, c - b
        local right = ac:Cross(ab).Unit
        local up = bc:Cross(right).Unit
        local back = bc.Unit
        local height = math.abs(ab:Dot(up))
        return CFrame.fromMatrix((a + b) / 2, right, up, back), Vector3.new(0.02, height, math.abs(ab:Dot(back))),
            CFrame.fromMatrix((a + c) / 2, -right, up, -back), Vector3.new(0.02, height, math.abs(ac:Dot(back)))
    end

    function ChinaHat.shape(self)
        local s = self.settings
        local r = clamp(s.radius, 0.3, 3)
        local ht = clamp(s.height, 0.1, 2)
        local n = clamp(floor(s.segments), 6, 48)
        local key = string.format("%.3f|%.3f|%d", r, ht, n)
        if self.shapeKey == key then
            return self.shapeList
        end
        local list = {}
        local apex = Vector3.new(0, ht, 0)
        for i = 0, n - 1 do
            local a0, a1 = i / n * 2 * math.pi, (i + 1) / n * 2 * math.pi
            local p0 = Vector3.new(r * math.cos(a0), 0, r * math.sin(a0))
            local p1 = Vector3.new(r * math.cos(a1), 0, r * math.sin(a1))
            local c1, s1, c2, s2 = tri(apex, p0, p1)
            list[#list + 1] = { c1, s1 }
            list[#list + 1] = { c2, s2 }
        end
        self.shapeKey, self.shapeList = key, list
        return list
    end

    function ChinaHat.hat(self, key)
        self.hats = self.hats or {}
        local list = self:shape()
        local h = self.hats[key]
        if h and h.n == #list and h.parts[1].Parent then
            return h
        end
        if h then
            for _, part in ipairs(h.parts) do
                part:Destroy()
            end
        end
        local folder = workspace.CurrentCamera
        local parts = table.create(#list)
        for i, sh in ipairs(list) do
            local w = Instance.new("WedgePart")
            w.Name = "isreal_hat"
            w.Anchored = true
            w.CanCollide = false
            w.CanQuery = false
            w.CanTouch = false
            w.CastShadow = false
            w.Material = Enum.Material.SmoothPlastic
            w.Size = sh[2]
            w.Parent = folder
            parts[i] = w
        end
        h = { parts = parts, n = #list, cfs = table.create(#list) }
        self.hats[key] = h
        return h
    end

    function ChinaHat.place(self, h, head, color, show)
        local s = self.settings
        local list = self:shape()
        local tr = show and clamp(s.transparency, 0, 0.95) or 1
        local base = head.CFrame * CFrame.new(0, head.Size.Y / 2 + 0.02, 0)
        for i, sh in ipairs(list) do
            local part = h.parts[i]
            h.cfs[i] = base * sh[1]
            if part.Size ~= sh[2] then
                part.Size = sh[2]
            end
            if part.Color ~= color then
                part.Color = color
            end
            if part.Transparency ~= tr then
                part.Transparency = tr
            end
        end
        workspace:BulkMoveTo(h.parts, h.cfs, Enum.BulkMoveMode.FireCFrameChanged)
    end

    function ChinaHat.onRender(self)
        local s = self.settings
        local color = s.color
        if s.rainbow then
            color = Color3.fromHSV((os.clock() * 0.25) % 1, 0.75, 1)
        end
        local seen = {}
        local rp = hookState.redpack
        local me = rp and rp.localBody and rp:localBody()
        local head = headOf(me)
        if head then
            local h = self:hat("me")
            seen.me = true
            local show = true
            if s.hideFirstPerson and (camera.CFrame.Position - head.Position).Magnitude < 2 then
                show = false
            end
            self:place(h, head, color, show)
        end
        if s.others then
            local mine = myTeam()
            for _, rec in ipairs(Others.list()) do
                local p = rec.player
                local oh = not rec.dead and headOf(rec.body)
                if p and oh and p:GetAttribute("Spectator") ~= true then
                    local team = p:GetAttribute("Team") or 0
                    if not (s.enemiesOnly and mine ~= 0 and team == mine) then
                        local key = "p" .. tostring(rec.id)
                        seen[key] = true
                        self:place(self:hat(key), oh, color, true)
                    end
                end
            end
        end
        for key, h in pairs(self.hats or {}) do
            if not seen[key] then
                for _, part in ipairs(h.parts) do
                    part:Destroy()
                end
                self.hats[key] = nil
            end
        end
    end

    function ChinaHat.onDisable(self)
        for key, h in pairs(self.hats or {}) do
            for _, part in ipairs(h.parts) do
                part:Destroy()
            end
            self.hats[key] = nil
        end
    end
end

do
    local FastBuy = register({
        name = "FastBuy",
        category = "World",
        settings = {
            delay = 0.25,
            rate = 8,
        },
        tag = function(self)
            return string.format("%d/s", self.settings.rate)
        end,
    })

    function FastBuy.repeatClick(self, slot, inner, shop, args)
        local token = {}
        hookState.fastBuyToken = token
        task.spawn(function()
            pcall(setthreadidentity, 2)
            local function holding()
                local fb = hookState.fastBuy
                return hookState.fastBuyToken == token and fb and fb.enabled and shop.isOpen()
                    and slot.hi and slot.hi.Visible
                    and UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
            end
            local t0 = os.clock()
            while os.clock() - t0 < clamp(self.settings.delay, 0, 2) do
                if not holding() then
                    return
                end
                task.wait()
            end
            while holding() do
                pcall(inner, table.unpack(args, 1, args.n))
                task.wait(1 / clamp(self.settings.rate, 1, 20))
            end
        end)
    end

    function FastBuy.install(self)
        hookState.fastBuy = FastBuy
        if hookState.fastBuyHooked then
            return
        end
        local okC, Container = pcall(need, ClientFolder, "Container")
        local okS, ShopGui = pcall(need, ClientFolder, "ShopGui")
        if not (okC and okS and type(Container) == "table" and type(Container.slot) == "function"
            and type(ShopGui) == "table" and type(ShopGui.isOpen) == "function") then
            return
        end
        local slotFn = Container.slot
        Container.slot = function(x, y, def, ...)
            local slot = slotFn(x, y, def, ...)
            if type(slot) == "table" and type(slot.click) == "function" and not slot.inv then
                local inner = slot.click
                slot.click = function(...)
                    local r = table.pack(inner(...))
                    local fb = hookState.fastBuy
                    if fb and fb.enabled and ShopGui.isOpen() and select(1, ...) == 0 then
                        fb:repeatClick(slot, inner, ShopGui, table.pack(...))
                    end
                    return table.unpack(r, 1, r.n)
                end
            end
            return slot
        end
        hookState.fastBuyHooked = true
    end

    function FastBuy.onEnable(self)
        self:install()
    end

    function FastBuy.onDisable(self)
        hookState.fastBuyToken = nil
    end
end

---------------------------------------------------------------------------
-- module : Interface
---------------------------------------------------------------------------

do
    local Interface = register({
        name = "Interface",
        category = "Visual",
        settings = {
            accent = Theme.red,
            fade = Theme.dark,
            size = 1,
            font = "Arial",
            blur = true,
            background = true,
            bgAlpha = 0.55,
            textShadow = true,
            wmX = 0,
            wmY = 0,
            arrX = 0,
            arrY = 0,
            logo = true,
            logoAlpha = 0,
            theme = "Blue",
            themeApplied = "",
        },
        tag = function(self)
            return self.settings.theme ~= "Custom" and self.settings.theme or self.settings.font
        end,
    })
    Interface.colorDefaults = { accent = Theme.red, fade = Theme.dark }
    Interface.hidden = { wmX = true, wmY = true, arrX = true, arrY = true, themeApplied = true }
    Interface.THEMES = {
        Blue = {
            accent = Color3.fromRGB(47, 140, 255),
            fade = Color3.fromRGB(192, 216, 255),
            mods = {
                Cape = { color = Color3.fromRGB(47, 140, 255) },
                ChinaHat = { color = Color3.fromRGB(47, 140, 255) },
                SwordGlow = { color = Color3.fromRGB(47, 140, 255) },
                TexturePack = { color = Color3.fromRGB(30, 108, 255) },
                Keystrokes = { color = Color3.fromRGB(74, 163, 255) },
                KillAura = { ringColor = Color3.fromRGB(47, 140, 255), flashColor = Color3.fromRGB(159, 208, 255) },
                Scaffold = { previewColor = Color3.fromRGB(60, 140, 255) },
                PlayerESP = { enemy = Color3.fromRGB(47, 140, 255) },
                Chams = { enemy = Color3.fromRGB(60, 120, 255) },
                WallESP = { enemy = Color3.fromRGB(60, 120, 255) },
                Trajectories = { silent = Color3.fromRGB(74, 163, 255) },
                GlowESP = { color = Color3.fromRGB(47, 140, 255) },
                Nuker = { bedColor = Color3.fromRGB(47, 140, 255) },
            },
        },
        Red = {
            accent = Color3.fromRGB(186, 0, 0),
            fade = Color3.fromRGB(92, 0, 0),
            mods = {
                Cape = { color = Color3.fromRGB(225, 18, 18) },
                ChinaHat = { color = Color3.fromRGB(225, 18, 18) },
                SwordGlow = { color = Color3.fromRGB(225, 18, 18) },
                TexturePack = { color = Color3.fromRGB(225, 18, 18) },
                Keystrokes = { color = Color3.fromRGB(255, 70, 70) },
                KillAura = { ringColor = Color3.fromRGB(225, 18, 18), flashColor = Color3.fromRGB(255, 110, 110) },
                Scaffold = { previewColor = Color3.fromRGB(255, 60, 60) },
                PlayerESP = { enemy = Color3.fromRGB(230, 40, 40) },
                Chams = { enemy = Color3.fromRGB(240, 90, 110) },
                WallESP = { enemy = Color3.fromRGB(230, 40, 40) },
                Trajectories = { silent = Color3.fromRGB(255, 70, 70) },
                GlowESP = { color = Color3.fromRGB(225, 18, 18) },
                Nuker = { bedColor = Color3.fromRGB(230, 30, 30) },
            },
        },
    }
    Interface.choices = {
        theme = { "Blue", "Red", "Custom" },
        font = {
            "Arial", "ArialBold", "SourceSans", "SourceSansBold", "Gotham", "GothamBold",
            "Roboto", "RobotoMono", "Ubuntu", "Montserrat", "Nunito", "Oswald",
            "Michroma", "Sarpanch", "Jura", "TitilliumWeb", "Code", "Highway",
            "SciFi", "Arcade", "Bangers", "FredokaOne", "LuckiestGuy", "PermanentMarker",
        },
    }

    function Interface.layout(self, size, font)
        local okF, f = pcall(function()
            return Enum.Font[font]
        end)
        f = okF and f or Enum.Font.Arial
        size = clamp(size, 0.5, 2.5)
        if HUD.userScale ~= size or Theme.font ~= f then
            HUD.userScale = size
            Theme.font = f
            hudDirty = true
        end
    end

    function Interface.apply(self, accent, fade)
        if Theme.red == accent and Theme.dark == fade then
            return
        end
        local h, s, v = accent:ToHSV()
        Theme.red = accent
        Theme.dark = fade
        Theme.hot = Color3.fromHSV(h, s, min(1, v * 1.25 + 0.05))
        Theme.shadow = Color3.fromHSV(h, s, v * 0.15)
        hudDirty = true
        local menu = hookState.menu
        if menu and menu.retheme then
            pcall(menu.retheme)
        end
    end

    function Interface.useTheme(self)
        local s = self.settings
        local th = self.THEMES[s.theme]
        if s.themeApplied == s.theme then
            return
        end
        s.themeApplied = s.theme
        if not th then
            return
        end
        s.accent, s.fade = th.accent, th.fade
        for name, keys in pairs(th.mods) do
            local m = Modules[name]
            if m and m.settings then
                for k, c in pairs(keys) do
                    if typeof(m.settings[k]) == "Color3" then
                        m.settings[k] = c
                    end
                end
            end
        end
        configChanged()
        local menu = hookState.menu
        if menu and menu.rebuildCards then
            pcall(menu.rebuildCards)
        end
    end

    function Interface.onRender(self)
        self:useTheme()
        self:apply(self.settings.accent, self.settings.fade)
        self:layout(self.settings.size, self.settings.font)
    end

    function Interface.onDisable(self)
        local d = self.colorDefaults
        self:apply(d.accent, d.fade)
        Theme.hot = Color3.fromRGB(230, 30, 30)
        Theme.shadow = Color3.fromRGB(28, 4, 4)
        local menu = hookState.menu
        if menu and menu.retheme then
            pcall(menu.retheme)
        end
        self:layout(1, "Arial")
    end
end

---------------------------------------------------------------------------
-- module : NoBob + ViewModel
---------------------------------------------------------------------------

do
    local NoBob = register({
        name = "NoBob",
        category = "Visual",
        settings = {},
    })
    local okS, GameSettings = pcall(need, ClientFolder, "Settings")

    function NoBob.onRender(self)
        if okS and type(GameSettings) == "table" and type(GameSettings.v) == "table" and GameSettings.v.bob then
            self.restore = true
            GameSettings.v.bob = false
        end
    end

    function NoBob.onDisable(self)
        if okS and self.restore and type(GameSettings.v) == "table" then
            GameSettings.v.bob = true
        end
        self.restore = false
    end

    local ViewModel = register({
        name = "ViewModel",
        category = "Visual",
        settings = {
            x = 0,
            y = 0,
            z = 0,
        },
        tag = function(self)
            local s = self.settings
            return string.format("%.2f %.2f %.2f", s.x, s.y, s.z)
        end,
    })

    hookState.vmFn = function(p)
        if alive and ViewModel.enabled and type(p) == "table" and typeof(p.bob) == "CFrame" then
            local s = ViewModel.settings
            local q = table.clone(p)
            q.bob = CFrame.new(s.x * BLOCK, s.y * BLOCK, s.z * BLOCK) * p.bob
            return q
        end
        return p
    end

    if not hookState.vmHooked then
        local inner = Hand.frame
        Hand.frame = function(p, ...)
            local fn = hookState.vmFn
            if fn then
                local ok, q = pcall(fn, p)
                if ok and q then
                    p = q
                end
            end
            return inner(p, ...)
        end
        hookState.vmHooked = true
    end
end

---------------------------------------------------------------------------
-- module : AntiBlind
---------------------------------------------------------------------------

do
    local Reach = register({
        name = "Reach",
        category = "Combat",
        settings = {
            range = 6,
            keep = 3.5,
            step = 0.6,
        },
        offX = 0,
        offZ = 0,
        waits = 0,
        farHits = 0,
        tag = function(self)
            return string.format("%.1f", self.settings.range)
        end,
    })
    hookState.combatReachMod = Reach

    hookState.combatReachRange = function(base)
        local m = hookState.combatReachMod
        if m and m.enabled then
            return max(base, clamp(m.settings.range, 3, 8))
        end
        return base
    end

    hookState.combatReachBusy = function()
        local m = hookState.combatReachMod
        if not (m and m.enabled and alive) then
            return false
        end
        if m.offX * m.offX + m.offZ * m.offZ > 0.0025 then
            return true
        end
        return KillAura.enabled and KillAura.target ~= nil
    end

    function Reach.inServerReach(self, rec, reach)
        local b = hookState.moveBudget
        if not b.sx then
            return true
        end
        local ex, ey, ez = b.sx, b.sy + Physics.EYE, b.sz
        local hx, hy, hz = hitboxPoint(rec, ex, ey, ez, 0)
        local ok = dist3(ex, ey, ez, hx, hy, hz) <= reach
        if ok then
            local eye = Controller.eye()
            local rx, ry, rz = hitboxPoint(rec, eye.X, eye.Y, eye.Z, 0)
            if dist3(eye.X, eye.Y, eye.Z, rx, ry, rz) > reach then
                self.farHits = self.farHits + 1
                self.lastFar = dist3(eye.X, eye.Y, eye.Z, rx, ry, rz)
            end
        end
        return ok
    end

    function Reach.goal(self)
        self.needFlat = 0
        local t = KillAura.enabled and KillAura.target or nil
        if not t or LocalPlayer:GetAttribute("Dead") == true then
            return 0, 0
        end
        local fly = hookState.flyMod
        if fly and fly.enabled then
            return 0, 0
        end
        local eye = Controller.eye()
        local hx, hy, hz = hitboxPoint(t, eye.X, eye.Y, eye.Z, 0)
        local dx, dy, dz = hx - eye.X, hy - eye.Y, hz - eye.Z
        local flat = sqrt(dx * dx + dz * dz)
        if flat < 1e-3 then
            return 0, 0
        end
        local want = clamp(self.settings.keep, 1, max(1, KillAura.settings.reach - 0.2))
        local wantFlat = sqrt(max(0.25, want * want - dy * dy))
        local need = flat - wantFlat
        if need <= 0 then
            return 0, 0
        end
        need = min(need, clamp(self.settings.range, 3, 8) - want + 0.5)
        self.needFlat = need
        return dx / flat * need, dz / flat * need
    end

    function Reach.onTick(self)
        local gx, gz = self:goal()
        local dx, dz = gx - self.offX, gz - self.offZ
        local d = sqrt(dx * dx + dz * dz)
        if d < 0.02 then
            self.offX, self.offZ = gx, gz
            return
        end
        local step = min(d, clamp(self.settings.step, 0.1, 1.5), hookState.offsetAllowance())
        if step <= 0 then
            return
        end
        self.offX, self.offZ = self.offX + dx / d * step, self.offZ + dz / d * step
        hookState.spendOffset(step)
    end

    function Reach.onDisable(self)
        self.offX, self.offZ = 0, 0
    end

    if not hookState.combatReachTp then
        hookState.combatReachTp = Remotes.Teleport.OnClientEvent:Connect(function()
            local m = hookState.combatReachMod
            if m then
                m.offX, m.offZ = 0, 0
            end
        end)
    end
end

do
    local AimAssist = register({
        name = "AimAssist",
        category = "Combat",
        settings = {
            range = 6,
            fov = 90,
            speed = 0.25,
            holdSecs = 0.5,
            swordsOnly = true,
            vertical = true,
            teammates = false,
        },
        tag = function(self)
            return string.format("%.0f", self.settings.fov)
        end,
    })
    hookState.aimAssistMod = AimAssist

    function AimAssist.valid(self, rec, mine)
        local player = rec.player
        if rec.dead or rec.villager or rec.mob then
            return false
        end
        if player and player:GetAttribute("Spectator") == true then
            return false
        end
        local team = player and (player:GetAttribute("Team") or 0) or 0
        if mine ~= 0 and team == mine and not self.settings.teammates then
            return false
        end
        if hookState.isBotRec(rec) then
            return false
        end
        return true
    end

    function AimAssist.angles(self, st, rec, ex, ey, ez)
        local ax, ay, az = aimPointOf(rec, ex, ey, ez)
        local yaw, pitch = Aim.toward(ex, ey, ez, ax, ay, az)
        local dyaw = (yaw - st.yaw + 180) % 360 - 180
        return dyaw, pitch - st.pitch, dist3(ex, ey, ez, ax, ay, az)
    end

    function AimAssist.pick(self, st, ex, ey, ez)
        local s = self.settings
        local mine = myTeam()
        local half = clamp(s.fov, 10, 360) / 2
        local range = clamp(s.range, 2, 8)
        local cur = self.target
        if cur then
            local alive = false
            for _, rec in ipairs(Others.list()) do
                if rec == cur or (rec.player ~= nil and rec.player == cur.player) then
                    cur, alive = rec, true
                    break
                end
            end
            if alive and self:valid(cur, mine) then
                local dy, dp, d = self:angles(st, cur, ex, ey, ez)
                if d <= range + 0.5 and abs(dy) <= half + 15 then
                    return cur, dy, dp
                end
            end
        end
        local best, bestA, bdy, bdp
        for _, rec in ipairs(Others.list()) do
            if self:valid(rec, mine) then
                local dy, dp, d = self:angles(st, rec, ex, ey, ez)
                local a = sqrt(dy * dy + dp * dp)
                if d <= range and abs(dy) <= half and (not bestA or a < bestA) then
                    best, bestA, bdy, bdp = rec, a, dy, dp
                end
            end
        end
        return best, bdy, bdp
    end

    function AimAssist.onRender(self)
        local now = os.clock()
        local dt = clamp(now - (self.lastFrame or now), 0, 0.1)
        self.lastFrame = now
        local s = self.settings
        if hookState.gameWindowOpen() or LocalPlayer:GetAttribute("Dead") == true then
            self.target = nil
            return
        end
        if s.swordsOnly and not heldIsSword() then
            self.target = nil
            return
        end
        if UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then
            self.clickAt = now
        end
        if not self.clickAt or now - self.clickAt > clamp(s.holdSecs, 0, 3) then
            self.target = nil
            return
        end
        local st = Controller.state()
        local eye = Controller.eye()
        if not (st and eye) then
            return
        end
        local target, dy, dp = self:pick(st, eye.X, eye.Y, eye.Z)
        self.target = target
        if not target then
            return
        end
        local k = 1 - (1 - clamp(s.speed, 0.01, 1)) ^ (dt * 60)
        if abs(dy) > 0.8 then
            st.yaw = st.yaw + dy * k
        end
        if s.vertical and abs(dp) > 0.8 then
            st.pitch = clamp(st.pitch + dp * k, -90, 90)
        end
        self.frames = (self.frames or 0) + 1
    end

    function AimAssist.onDisable(self)
        self.target, self.clickAt, self.lastFrame = nil, nil, nil
    end
end

do
    local MidAir = register({
        name = "MidAir",
        category = "World",
        settings = {
            voidDepth = 4,
            slack = 8,
            voidSave = false,
            ghost = true,
            ghostSecs = 20,
            maxRide = 17,
            desync = "Follow",
            autoEquip = true,
            jumpBlock = true,
            trail = false,
            safeWalk = true,
            thirdPerson = true,
            airCatch = true,
            followCap = 18,
            catchHop = 9,
            catchStep = 0.45,
        },
        placed = 0,
        floats = 0,
        tag = function(self)
            if hookState.midAirGhostOn and self.ghostSince and not hookState.moveBuf then
                return string.format("%.1f", max(0, clamp(self.settings.ghostSecs, 1, 60) - (os.clock() - self.ghostSince)))
            end
            return "Packet_Bypass"
        end,
    })
    hookState.midAirMod = MidAir
    MidAir.choices = { desync = { "Follow", "Anchor" } }
    MidAir.air = isAir
    MidAir.scaffold = Scaffold
    MidAir.aimRef = Aim

    function MidAir.holdingBlock(self)
        local held = Inv.held()
        local def = held and Items.defs[held.key]
        return def and def.block and not def.ladder and def or nil, held
    end

    function MidAir.lookHits(self, ex, ey, ez, yaw, pitch, sx, sy, sz, nx, ny, nz)
        local ry, rp = rad(yaw), rad(pitch)
        local dx, dy, dz = -math.sin(ry) * math.cos(rp), -math.sin(rp), math.cos(ry) * math.cos(rp)
        local hx, hy, hz, hnx, hny, hnz = World:raycast(ex, ey, ez, dx, dy, dz, MidAir.REACH)
        return hx == sx and hy == sy and hz == sz and hnx == nx and hny == ny and hnz == nz
    end

    MidAir.REACH = 7.9

    function MidAir.ghostSet(x, y, z, id)
        World:edit(x, y, z, id or Blocks.id.white_wool, false)
        WorldRender.update(x, y, z)
    end

    function MidAir.clearCell(x, y, z)
        World:edit(x, y, z, Blocks.AIR, false)
        WorldRender.update(x, y, z)
    end

    function MidAir.note(self, st, what, x, y, z)
        local ev = self.events or {}
        self.events = ev
        ev[#ev + 1] = string.format("%.2f %s %d,%d,%d feet %.1f,%.1f,%.1f %s", os.clock(), what, x, y, z, st.x, st.y, st.z, st.onGround and "G" or "A")
        if #ev > 60 then
            table.remove(ev, 1)
        end
    end

    function MidAir.standingOn(self, st, x, y, z)
        if abs(st.y - (y + 1)) > 0.25 then
            return false
        end
        local hw = Physics.HALF_W
        return st.x + hw > x and st.x - hw < x + 1 and st.z + hw > z and st.z - hw < z + 1
    end

    function MidAir.openBelow(self, x, y, z)
        for d = 1, clamp(floor(self.settings.voidDepth), 1, 40) do
            if not isAir(x, y - d, z) then
                return false
            end
        end
        return true
    end

    function MidAir.dir(self, st)
        local mx, mz = st.mx or 0, st.mz or 0
        if mx * mx + mz * mz < 0.0025 then
            local r = rad(st.yaw)
            mx, mz = -math.sin(r), math.cos(r)
        end
        if abs(mx) >= abs(mz) then
            return mx > 0 and 1 or -1, 0
        end
        return 0, mz > 0 and 1 or -1
    end

    function MidAir.needSecs(self, def, held)
        local bdef = World.blocks[def.block]
        local rel = bdef and Items.relHardness(held, bdef, true, nil) or 0
        if rel == huge then
            return 0
        end
        if rel <= 0 then
            return 99
        end
        return (math.ceil(1 / rel) + clamp(self.settings.slack, 6, 20)) / 20
    end

    function MidAir.isMine(self, x, y, z)
        local m = self.mine
        return m ~= nil and m[x .. "," .. y .. "," .. z] == true and World:isPlaced(x, y, z)
    end

    function MidAir.support(self, st)
        local fx, fy, fz = floor(st.x), floor(st.y + 0.001) - 1, floor(st.z)
        local r = rad(st.yaw)
        local lx, lz = -math.sin(r), math.cos(r)
        local best, bestScore
        local dirs = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
        local own
        if self:isMine(fx, fy, fz) then
            own = { fx, fz }
        else
            local hw = Physics.HALF_W
            for _, o in ipairs({ { -hw, -hw }, { hw, -hw }, { -hw, hw }, { hw, hw } }) do
                local cx, cz = floor(st.x + o[1]), floor(st.z + o[2])
                if self:isMine(cx, fy, cz) then
                    own = { cx, cz }
                    break
                end
            end
        end
        if own then
            fx, fz = own[1], own[2]
            for _, d in ipairs(dirs) do
                local tx, tz = fx + d[1], fz + d[2]
                if isAir(tx, fy, tz) and self:openBelow(tx, fy, tz) then
                    local score = d[1] * lx + d[2] * lz
                    if not bestScore or score > bestScore then
                        best, bestScore = { fx, fy, fz, dx = d[1], dz = d[2], solid = true }, score
                    end
                end
            end
            return best
        end
        for ox = -1, 1 do
            for oz = -1, 1 do
                local ex, ez = fx + ox, fz + oz
                if isSolid(ex, fy, ez) then
                    for _, d in ipairs(dirs) do
                        local sx, sz = ex + d[1], ez + d[2]
                        if isAir(sx, fy, sz) and isAir(sx + d[1], fy, sz + d[2])
                            and self:openBelow(sx, fy, sz) and self:openBelow(sx + d[1], fy, sz + d[2]) then
                            local cx, cz = sx + 0.5 - st.x, sz + 0.5 - st.z
                            local dist = sqrt(cx * cx + cz * cz)
                            local score = d[1] * lx + d[2] * lz + (cx * lx + cz * lz) / max(dist, 0.1) * 0.5 - dist * 0.3
                            if not bestScore or score > bestScore then
                                best, bestScore = { sx, fy, sz, dx = d[1], dz = d[2], solid = false, ex = ex, ez = ez }, score
                            end
                        end
                    end
                end
            end
        end
        return best
    end

    function MidAir.groundTick(self, st)
        if self.pendingBreak then
            return
        end
        local d = self:support(st)
        if not d then
            return
        end
        local key = d[1] .. "," .. d[2] .. "," .. d[3]
        local cur = self.dug
        if cur and cur.key == key and cur.dx == d.dx and cur.dz == d.dz then
            return
        end
        if cur and cur.solid and (cur.key == key or (d.solid and isSolid(cur[1], cur[2], cur[3])
            and abs(cur[1] + 0.5 - st.x) < 1.3 and abs(cur[3] + 0.5 - st.z) < 1.3 and os.clock() - cur.at > 0)) then
            if cur.key == key or not d.solid then
                return
            end
        end
        if cur and not cur.solid and not d.solid and isAir(cur[1], cur[2], cur[3]) and isSolid(cur.ex, cur[2], cur.ez)
            and isAir(cur[1] + cur.dx, cur[2], cur[3] + cur.dz) then
            local r = rad(st.yaw)
            local facing = cur.dx * -math.sin(r) + cur.dz * math.cos(r)
            local cx, cz = cur[1] + 0.5 - st.x, cur[3] + 0.5 - st.z
            if facing > 0.2 and cx * cx + cz * cz < 6.25 then
                return
            end
        end
        Inv.act("dig", d[1], d[2], d[3])
        self:note(st, d.solid and "digOwn" or "digAir", d[1], d[2], d[3])
        d.key, d.at = key, os.clock()
        self.dug = d
        self.digs = (self.digs or 0) + 1
    end

    function MidAir.takeoff(self, st)
        local d = self.dug
        self.plan = nil
        if not d then
            return
        end
        local mx, mz = st.mx or 0, st.mz or 0
        if d.solid then
            d.dx, d.dz = self:dir(st)
        elseif mx * mx + mz * mz > 0.0004 and (mx * d.dx + mz * d.dz) <= 0 then
            return
        end
        local x, y, z = d[1], d[2], d[3]
        local tx, tz = x + d.dx, z + d.dz
        if not isAir(tx, y, tz) then
            return
        end
        local steps = {}
        if not d.solid then
            if not isAir(x, y, z) or not isSolid(d.ex, y, d.ez) then
                return
            end
            steps[#steps + 1] = { "place", x, y, z, d.ex, y, d.ez, d.dx, 0, d.dz }
        elseif not isSolid(x, y, z) then
            return
        end
        steps[#steps + 1] = { "place", tx, y, tz, x, y, z, d.dx, 0, d.dz }
        steps[#steps + 1] = { "break", x, y, z, key = d.key }
        self.plan = { steps = steps, i = 1, started = os.clock() }
    end

    function MidAir.aimAt(self, st, step)
        local ox, oy, oz = hookState.packetOffset()
        local ex = st.x + (st.mx or 0) + ox
        local ey = st.y + (st.my or 0) + oy + Physics.EYE
        local ez = st.z + (st.mz or 0) + oz
        local yaw, pitch = Aim.toward(ex, ey, ez, step[5] + 0.5 + step[8] * 0.5, step[6] + 0.5 + step[9] * 0.5, step[7] + 0.5 + step[10] * 0.5)
        Aim.request(yaw, pitch, 4)
        local p = Aim.pending
        if p and p.priority == 4 then
            self.req = p
            self.reqStep = step
        end
    end

    function MidAir.runPlan(self, st, def, held)
        local plan = self.plan
        local step = plan.steps[plan.i]
        if not step then
            self.plan = nil
            return
        end
        local d0 = self.dug
        local deadline = max(plan.started + 5, d0 and (d0.at + self:needSecs(def, held) + 3) or 0)
        if os.clock() > deadline then
            self.plan, self.pendingBreak = nil, nil
            self.timeouts = (self.timeouts or 0) + 1
            return
        end
        if step[1] == "break" then
            local d = self.dug
            if not (d and d.key == step.key) then
                self.plan = nil
                return
            end
            if not st.onGround or os.clock() - d.at < self:needSecs(def, held) or self:standingOn(st, step[2], step[3], step[4]) then
                self.pendingBreak = true
                return
            end
            self:note(st, "break", step[2], step[3], step[4])
            Inv.act("break", step[2], step[3], step[4])
            if self.mine then
                self.mine[step[2] .. "," .. step[3] .. "," .. step[4]] = nil
            end
            World:edit(step[2], step[3], step[4], Blocks.AIR, false)
            WorldRender.update(step[2], step[3], step[4])
            self.pendingBreak, self.dug = nil, nil
            self.floats = self.floats + 1
            hudDirty = true
            plan.i = plan.i + 1
            return
        end
        if not isAir(step[2], step[3], step[4]) then
            plan.i = plan.i + 1
            return
        end
        local req, b = self.req, hookState.moveBudget
        if req and self.reqStep == step and Aim.last == req and b and b.sx
            and self:lookHits(b.sx, b.sy + Physics.EYE, b.sz, req.yaw, req.pitch, step[5], step[6], step[7], step[8], step[9], step[10]) then
            self.req = nil
            if Scaffold.place(self, step[2], step[3], step[4], step[5], step[6], step[7], step[8], step[9], step[10], def) then
                self:note(st, "place", step[2], step[3], step[4])
                self.mine = self.mine or {}
                self.mine[step[2] .. "," .. step[3] .. "," .. step[4]] = true
                plan.i = plan.i + 1
                local nxt = plan.steps[plan.i]
                if nxt and nxt[1] == "place" then
                    self:aimAt(st, nxt)
                end
            end
            return
        end
        self:aimAt(st, step)
    end

    function MidAir.goal(self, st)
        local lead = 4
        local px, pz = st.x + (st.mx or 0) * lead, st.z + (st.mz or 0) * lead
        local layer
        local base = self.groundY
        if base and st.y >= base + 0.5 then
            layer = base
        else
            layer = floor(st.y + min(0, st.my or 0) * 2 + 0.001) - 1
        end
        for _, c in ipairs({ { floor(px), floor(pz) }, { floor(st.x), floor(st.z) } }) do
            if isAir(c[1], layer, c[2]) and self:openBelow(c[1], layer, c[2]) then
                return c[1], layer, c[2]
            end
        end
        return nil
    end

    function MidAir.path(self, gx, gy, gz, ex, ey, ez)
        local reach = self.REACH - 0.4
        local seen = { [gx .. "," .. gy .. "," .. gz] = true }
        local frontier = { { gx, gy, gz } }
        for _ = 0, 10 do
            local nextF = {}
            for _, c in ipairs(frontier) do
                local x, y, z = c[1], c[2], c[3]
                if dist3(ex, ey, ez, x + 0.5, y + 0.5, z + 0.5) <= reach then
                    for _, n in ipairs(NEIGHBOURS) do
                        local sx, sy, sz = x + n[1], y + n[2], z + n[3]
                        if isSolid(sx, sy, sz) then
                            return x, y, z, sx, sy, sz, n[4], n[5], n[6]
                        end
                    end
                end
                for _, n in ipairs(NEIGHBOURS) do
                    local ax, ay, az = x + n[1], y + n[2], z + n[3]
                    local k = ax .. "," .. ay .. "," .. az
                    if not seen[k] and ay <= gy + 1 and isAir(ax, ay, az)
                        and dist3(ex, ey, ez, ax + 0.5, ay + 0.5, az + 0.5) <= reach + 1.5 then
                        seen[k] = true
                        nextF[#nextF + 1] = { ax, ay, az }
                    end
                end
            end
            frontier = nextF
            if #frontier == 0 then
                break
            end
        end
        return nil
    end

    function MidAir.rescueStep(self, st, def)
        local gx, gy, gz = self:goal(st)
        if not gx then
            return nil
        end
        local ox, oy, oz = hookState.packetOffset()
        local ex = st.x + (st.mx or 0) + ox
        local ey = st.y + (st.my or 0) + oy + Physics.EYE
        local ez = st.z + (st.mz or 0) + oz
        local bx, by, bz, sx, sy, sz, nx, ny, nz = self:path(gx, gy, gz, ex, ey, ez)
        if not bx then
            self.noPath = (self.noPath or 0) + 1
            return nil
        end
        if not Scaffold.check(Scaffold, bx, by, bz, sx, sy, sz, nx, ny, nz, def) then
            return nil
        end
        return { "place", bx, by, bz, sx, sy, sz, nx, ny, nz }
    end

    function MidAir.rescue(self, st, def)
        local req, b, rs = self.req, hookState.moveBudget, self.reqStep
        if req and rs and Aim.last == req and b and b.sx then
            self.req = nil
            if isAir(rs[2], rs[3], rs[4]) and isSolid(rs[5], rs[6], rs[7])
                and self:lookHits(b.sx, b.sy + Physics.EYE, b.sz, req.yaw, req.pitch, rs[5], rs[6], rs[7], rs[8], rs[9], rs[10]) then
                if Scaffold.place(self, rs[2], rs[3], rs[4], rs[5], rs[6], rs[7], rs[8], rs[9], rs[10], def) then
                    self:note(st, "rescue", rs[2], rs[3], rs[4])
                    self.rescues = (self.rescues or 0) + 1
                end
            else
                self.missAim = (self.missAim or 0) + 1
            end
        end
        local step = self:rescueStep(st, def)
        if step then
            self:aimAt(st, step)
        end
    end

    function MidAir.clearGhosts(self, reason)
        if hookState.midAirGhostOn and next(self.ghosts or {}) then
            local st = Controller.state()
            self.lastClear = string.format("%s @%.1f y%.2f", tostring(reason or "?"), os.clock(), st and st.y or 0)
            self.clearLog = self.clearLog or {}
            table.insert(self.clearLog, self.lastClear)
            if #self.clearLog > 12 then
                table.remove(self.clearLog, 1)
            end
        end
        for _, g in pairs(self.ghosts or {}) do
            if World:get(g[1], g[2], g[3]) == g[4] and not World:isPlaced(g[1], g[2], g[3]) then
                World:edit(g[1], g[2], g[3], Blocks.AIR, false)
                WorldRender.update(g[1], g[2], g[3])
            end
        end
        self.ghosts = {}
        self.ghostY = nil
        self.ghostAxis = nil
        hookState.midAirGhostOn = false
    end

    function MidAir.ghostTick(self, st, def)
        self.ghosts = self.ghosts or {}
        if hookState.midAirGhostOn then
            for _, g in pairs(self.ghosts) do
                if World:get(g[1], g[2], g[3]) ~= g[4] and isAir(g[1], g[2], g[3]) then
                    World:edit(g[1], g[2], g[3], g[4], false)
                    WorldRender.update(g[1], g[2], g[3])
                    self.ghostRestores = (self.ghostRestores or 0) + 1
                end
            end
        end
        local fx, fy, fz = floor(st.x), floor(st.y + 0.001) - 1, floor(st.z)
        if hookState.midAirGhostOn and self.ghostSince and not hookState.moveBuf
            and os.clock() - self.ghostSince > clamp(self.settings.ghostSecs, 1, 60) then
            self:clearGhosts("timeout")
            self.ghostTimeouts = (self.ghostTimeouts or 0) + 1
            self.ghostLock = true
            return
        end
        if st.onGround then
            local hw = Physics.HALF_W
            local onGhost = false
            local reach = 0.5 + hw + 0.05
            for _, g in pairs(self.ghosts) do
                if abs(g[2] + 1 - st.y) < 0.08 and abs(g[1] + 0.5 - st.x) < reach and abs(g[3] + 0.5 - st.z) < reach then
                    onGhost = true
                    break
                end
            end
            local realUnder = false
            if not onGhost then
                for _, o in ipairs({ { 0, 0 }, { -hw, -hw }, { hw, -hw }, { -hw, hw }, { hw, hw } }) do
                    if isSolid(floor(st.x + o[1]), fy, floor(st.z + o[2])) then
                        realUnder = true
                        break
                    end
                end
            end
            if onGhost then
                self.offGhostTicks = 0
            else
                self.offGhostTicks = (self.offGhostTicks or 0) + 1
                if self.offGhostTicks >= 3 then
                    realUnder = true
                end
            end
            if not onGhost and not realUnder then
                return
            end
            if not onGhost then
                if hookState.midAirGhostOn then
                    self:clearGhosts("landed")
                    self.ghostLands = (self.ghostLands or 0) + 1
                end
                self.ghostLock = nil
                if hookState.midAirThin and self.anchor then
                    self.catchup, self.catchFirst = true, true
                end
                hookState.midAirThin = nil
                self.realGroundAt = os.clock()
                self.lastGroundY = fy
                self.jumpFeet = st.y
                if not self.catchup then
                    self.groundPos = { st.x, st.y, st.z, os.clock() }
                end
            elseif self.ghostY and not self.ghostLock and self.settings.trail then
                self:ghostFloor(st, def, self.ghostY)
            end
            return
        end
        self.offGhostTicks = 0
        if self.ghostLock or not self.settings.ghost then
            return
        end
        if self.settings.jumpBlock and (st.my or 0) < 0 and not hookState.midAirGhostOn then
            local feet = self.jumpFeet
            local jx, jy, jz = floor(st.x), floor(st.y + 0.001) - 1, floor(st.z)
            local near = st.y - (jy + 1) < 0.6
            local fromJump = feet and jy + 1 >= feet + 0.5 and jy + 1 < feet + 2
            local catch = self.settings.airCatch and self:openBelow(jx, jy, jz)
            if near and (fromJump or catch) then
                if isAir(jx, jy, jz) and isAir(jx, jy + 1, jz) and isAir(jx, jy + 2, jz) then
                    if not hookState.midAirGhostOn then
                        if hookState.moveBuf and self.settings.desync ~= "Follow" and not self.anchor then
                            local gp = self.groundPos
                            if not (gp and gp[4] and os.clock() - gp[4] < 3) then
                                return
                            end
                            self.anchor = { gp[1], gp[2], gp[3] }
                            self.catchup, self.catchFirst = nil, nil
                        end
                        hookState.midAirGhostOn = true
                        hookState.midAirThin = true
                        self.fN, self.fSent, self.fFloor = 0, nil, nil
                        self.ghostSince = os.clock()
                    end
                    local key = jx .. "," .. jy .. "," .. jz
                    World:edit(jx, jy, jz, def.block, false)
                    WorldRender.update(jx, jy, jz)
                    self.ghosts[key] = { jx, jy, jz, def.block }
                    self.ghostY = jy
                    self.jumpFeet = jy + 1
                    self.jumpBlocks = (self.jumpBlocks or 0) + 1
                    self.ghostMade = (self.ghostMade or 0) + 1
                    return
                end
            end
        end
        if not self.settings.trail then
            local gy = hookState.midAirGhostOn and self.ghostY
            if gy and (st.my or 0) < 0 and st.y >= gy + 0.95 and st.y < gy + 1.8 then
                local mx, mz = st.mx or 0, st.mz or 0
                for _, p in ipairs({ { st.x, st.z }, { st.x + mx, st.z + mz }, { st.x + mx * 2, st.z + mz * 2 } }) do
                    local px, pz = floor(p[1]), floor(p[2])
                    local key = px .. "," .. gy .. "," .. pz
                    if not self.ghosts[key] and isAir(px, gy, pz) and isAir(px, gy + 1, pz) then
                        World:edit(px, gy, pz, def.block, false)
                        WorldRender.update(px, gy, pz)
                        self.ghosts[key] = { px, gy, pz, def.block }
                        self.ghostMade = (self.ghostMade or 0) + 1
                        self.sprintFills = (self.sprintFills or 0) + 1
                    end
                end
            end
            if gy and (st.my or 0) <= 0 and st.y < gy + 1 and st.y > gy + 0.3 then
                local hw = Physics.HALF_W
                for _, o in ipairs({ { 0, 0 }, { -hw, -hw }, { hw, -hw }, { -hw, hw }, { hw, hw } }) do
                    if self.ghosts[floor(st.x + o[1]) .. "," .. gy .. "," .. floor(st.z + o[2])] then
                        st.y = gy + 1
                        st.my = 0
                        self.ghostSnaps = (self.ghostSnaps or 0) + 1
                        break
                    end
                end
            end
            return
        end
        local layer = hookState.midAirGhostOn and self.ghostY
        if not layer then
            if (st.my or 0) >= 0 then
                return
            end
            local lg = self.lastGroundY
            layer = (lg and st.y >= lg + 0.2 and st.y < lg + 4) and lg or fy
        end
        if st.y < layer + 0.2 then
            return
        end
        if self.catchup and not hookState.midAirGhostOn then
            return
        end
        if hookState.moveBuf and not self.anchor then
            local gp = self.groundPos
            if not (gp and gp[4] and os.clock() - gp[4] < 3 and (gp[1] - st.x) ^ 2 + (gp[3] - st.z) ^ 2 < 36) then
                return
            end
        end
        local made = self:ghostFloor(st, def, layer)
        if not hookState.midAirGhostOn then
            if made == 0 then
                return
            end
            hookState.midAirGhostOn = true
            hookState.midAirThin = true
            local gp = self.groundPos
            self.fN, self.fSent, self.fFloor = 0, nil, nil
            if not self.anchor and gp and self.settings.desync ~= "Follow" then
                self.anchor = { gp[1], gp[2], gp[3] }
                self.catchup, self.catchFirst = nil, nil
            end
            self.ghostY = layer
            local now = os.clock()
            local rg = self.realGroundAt
            self.ghostSince = (rg and now - rg < 4) and rg or now
        end
        if (st.my or 0) <= 0 and st.y < layer + 1 and self.ghosts[floor(st.x) .. "," .. layer .. "," .. floor(st.z)] then
            st.y = layer + 1
            st.my = 0
            self.ghostSnaps = (self.ghostSnaps or 0) + 1
        end
    end

    function MidAir.ghostFloor(self, st, def, layer)
        local hw = Physics.HALF_W + 0.05
        local mx, mz = st.mx or 0, st.mz or 0
        local made = 0
        for _, k in ipairs({ 0, 2, 4 }) do
            local cx, cz = st.x + mx * k, st.z + mz * k
            for _, o in ipairs({ { -hw, -hw }, { hw, -hw }, { -hw, hw }, { hw, hw } }) do
                local x, z = floor(cx + o[1]), floor(cz + o[2])
                local key = x .. "," .. layer .. "," .. z
                if not self.ghosts[key] and isAir(x, layer, z) and self:openBelow(x, layer, z) then
                    World:edit(x, layer, z, def.block, false)
                    WorldRender.update(x, layer, z)
                    self.ghosts[key] = { x, layer, z, def.block }
                    made = made + 1
                    self.ghostMade = (self.ghostMade or 0) + 1
                end
            end
        end
        return made
    end

    function MidAir.equipTick(self, st)
        if st.onGround then
            if self.equipRestore and not hookState.midAirGhostOn and not hookState.midAirThin then
                if Inv.sel ~= self.equipRestore then
                    pcall(Inv.select, self.equipRestore)
                end
                self.equipRestore = nil
            end
            return
        end
        if heldBlockItem() or (st.my or 0) >= 0 or hookState.gameWindowOpen() then
            return
        end
        local fx, fy, fz = floor(st.x), floor(st.y + 0.001) - 1, floor(st.z)
        if not (isAir(fx, fy, fz) and self:openBelow(fx, fy, fz)) then
            return
        end
        local slot = findBlockSlot()
        if slot then
            self.equipRestore = self.equipRestore or Inv.sel
            pcall(Inv.select, slot)
            self.equips = (self.equips or 0) + 1
        end
    end

    function MidAir.viewTick(self)
        local want = self.enabled and self.settings.thirdPerson and hookState.midAirGhostOn and true or false
        if want and not self.viewHeld then
            View.claim("MidAir", 1)
            self.viewHeld = true
        elseif not want and self.viewHeld then
            View.release("MidAir")
            self.viewHeld = false
        end
    end

    function MidAir.onTick(self)
        self:viewTick()
        local st = Controller.state()
        if not st or st.flying then
            return
        end
        local sc = Modules.Scaffold
        if sc and sc.enabled then
            if hookState.midAirGhostOn then
                self:clearGhosts("scaffold")
            end
            hookState.midAirThin = nil
            self.anchor, self.catchup, self.catchFirst = nil, nil, nil
            self.plan, self.req, self.reqStep, self.dug, self.pendingBreak, self.wasGround = nil, nil, nil, nil, nil, nil
            return
        end
        if st.onGround and not hookState.midAirGhostOn and not hookState.midAirThin and not self.anchor then
            self.groundPos = { st.x, st.y, st.z, os.clock() }
            self.lastGroundY = floor(st.y + 0.001) - 1
            self.jumpFeet = st.y
        end
        if self.settings.autoEquip and self.settings.ghost then
            pcall(self.equipTick, self, st)
        end
        local gdef = self:holdingBlock()
        if gdef or hookState.midAirGhostOn or hookState.midAirThin then
            pcall(self.ghostTick, self, st, gdef or { block = Blocks.id.white_wool })
        end
        if self.settings.ghost then
            self.plan, self.req, self.reqStep, self.dug, self.pendingBreak, self.wasGround = nil, nil, nil, nil, nil, nil
            return
        end
        if LocalPlayer:GetAttribute("Dead") == true and (self.anchor or hookState.midAirThin) then
            self:clearGhosts("dead")
            hookState.midAirThin = nil
            self.anchor, self.catchup, self.catchFirst, self.groundPos = nil, nil, nil, nil
        end
        if hookState.gameWindowOpen() or LocalPlayer:GetAttribute("Dead") == true then
            self.plan, self.wasGround = nil, nil
            return
        end
        if not self.plan then
            self.pendingBreak = nil
        end
        local def, held = self:holdingBlock()
        if not def then
            self.plan, self.pendingBreak = nil, nil
            return
        end
        local dg = self.dug
        if dg and not self.plan and ((dg[1] + 0.5 - st.x) ^ 2 + (dg[3] + 0.5 - st.z) ^ 2) > 16 then
            self.dug = nil
        end
        if st.onGround then
            if self.plan and self.pendingBreak then
                self:runPlan(st, def, held)
            else
                self.plan = nil
            end
            self.wasGround = true
            self.groundY = floor(st.y + 0.001) - 1
            self:groundTick(st)
            return
        end
        if self.wasGround then
            self.wasGround = false
            self:takeoff(st)
        end
        if self.plan then
            self:runPlan(st, def, held)
        end
        local pl = self.plan
        local nxt = pl and pl.steps[pl.i]
        if self.settings.voidSave and (not nxt or nxt[1] == "break") then
            self:rescue(st, def)
        end
    end

    do
        if hookState.midAirTp then
            hookState.midAirTp:Disconnect()
        end
        hookState.midAirTp = Remotes.Teleport.OnClientEvent:Connect(function()
            local m = hookState.midAirMod
            if m and m.clearGhosts then
                if m.anchor or hookState.midAirGhostOn or hookState.midAirThin then
                    local st = Controller.state()
                    local a = m.anchor or { 0, 0, 0 }
                    print(string.format("[MidAir] setback during desync: client %.1f,%.1f,%.1f anchor %.1f,%.1f,%.1f catchup %s thin %s ghostOn %s",
                        st.x, st.y, st.z, a[1], a[2], a[3], tostring(m.catchup), tostring(hookState.midAirThin), tostring(hookState.midAirGhostOn)))
                end
                m.ghostSetbacks = (m.ghostSetbacks or 0) + ((hookState.midAirGhostOn or hookState.midAirThin) and 1 or 0)
                m:clearGhosts("teleport")
                hookState.midAirThin = nil
                m.anchor, m.catchup, m.catchFirst = nil, nil, nil
            end
        end)
    end

    function MidAir.onDisable(self)
        View.release("MidAir")
        self.viewHeld = false
        self:clearGhosts("disable")
        hookState.midAirThin = nil
        self.anchor, self.catchup, self.catchFirst = nil, nil, nil
        self.plan, self.req, self.reqStep, self.dug, self.pendingBreak, self.wasGround = nil, nil, nil, nil, nil, nil
    end
end

do
    local AutoBridge = register({
        name = "AutoBridge",
        category = "World",
        settings = {
            mode = "Legit",
            eagle = true,
            autoPlace = true,
            delay = 4,
            sneakHold = 2,
        },
        placed = 0,
        cool = 0,
        hold = 0,
        tag = function(self)
            return self.settings.mode
        end,
    })
    AutoBridge.choices = { mode = { "Legit", "Eagle" } }
    hookState.autoBridgeMod = AutoBridge

    function AutoBridge.holdingBlock(self)
        local held = Inv.held()
        local def = held and Items.defs[held.key]
        return def and def.block and def or nil
    end

    function AutoBridge.atEdge(self, st)
        local fy = floor(st.y + 0.001) - 1
        if not isAir(floor(st.x), fy, floor(st.z)) then
            return false
        end
        local hw = Physics.HALF_W
        for _, o in ipairs({ { -hw, -hw }, { hw, -hw }, { -hw, hw }, { hw, hw } }) do
            if not isAir(floor(st.x + o[1]), fy, floor(st.z + o[2])) then
                return true
            end
        end
        return false
    end

    function AutoBridge.editInput(self, input)
        if not self.settings.eagle or UIState.any() or input.sneak then
            return
        end
        local st = Controller.state()
        if not (st and st.onGround) or st.flying or not self:holdingBlock() then
            self.hold = 0
            return
        end
        if self:atEdge(st) then
            self.hold = max(0, floor(self.settings.sneakHold))
            input.sneak = true
        elseif self.hold > 0 then
            self.hold = self.hold - 1
            input.sneak = true
        end
    end

    function AutoBridge.aimedCell(self, st)
        local eye, dir = Controller.eye()
        if not (eye and dir) then
            return nil
        end
        local hx, hy, hz, nx, ny, nz = World:raycast(eye.X, eye.Y, eye.Z, dir.X, dir.Y, dir.Z, Build.REACH)
        if not hx or ny == nil then
            return nil
        end
        local bx, by, bz = hx + nx, hy + ny, hz + nz
        local fy = floor(st.y + 0.001) - 1
        if by ~= fy or ny ~= 0 then
            return nil
        end
        local hw = Physics.HALF_W + 1.05
        if abs(bx + 0.5 - st.x) > hw or abs(bz + 0.5 - st.z) > hw then
            return nil
        end
        return bx, by, bz, hx, hy, hz, nx, ny, nz
    end

    function AutoBridge.onTick(self)
        if self.cool > 0 then
            self.cool = self.cool - 1
        end
        if self.settings.mode == "Eagle" or not self.settings.autoPlace or self.cool > 0 then
            return
        end
        if UIState.any() or LocalPlayer:GetAttribute("Dead") == true then
            return
        end
        local def = self:holdingBlock()
        local st = Controller.state()
        if not (def and st) or st.flying then
            return
        end
        local bx, by, bz, sx, sy, sz, nx, ny, nz = self:aimedCell(st)
        if not bx then
            return
        end
        if Scaffold.place(self, bx, by, bz, sx, sy, sz, nx, ny, nz, def) then
            self.cool = max(1, floor(self.settings.delay))
        end
    end

    function AutoBridge.onDisable(self)
        self.hold, self.cool = 0, 0
    end
end

do
    local AntiBot = register({
        name = "AntiBot",
        category = "Combat",
        settings = {
            mode = "Decoy",
        },
        tag = function(self)
            return self.settings.mode
        end,
    })
    AntiBot.choices = { mode = { "Decoy", "All" } }
    hookState.antiBotMod = AntiBot

    function AntiBot.count(self)
        local n = 0
        for _, rec in ipairs(Others.list()) do
            if hookState.isBotRec(rec) then
                n = n + 1
            end
        end
        return n
    end
end

do
    local MoreKB = register({
        name = "MoreKB",
        category = "Combat",
        settings = {
            mode = "LegitFast",
        },
        hits = 0,
        sprintHits = 0,
        resprints = 0,
        tag = function(self)
            return self.settings.mode
        end,
    })
    MoreKB.choices = { mode = { "LegitFast", "Keep" } }
    hookState.moreKBMod = MoreKB

    function MoreKB.canSprint(self, st)
        if st.sneaking or st.flying or st.inWater or st.inLava or st.collidedH then
            return false
        end
        local input = hookState.physInput
        if type(input) ~= "table" or (input.forward or 0) < 0.8 or input.usingItem then
            return false
        end
        return true
    end

    hookState.moreKBHitFn = function(orig, level)
        local m = hookState.moreKBMod
        local st = Controller.state()
        if not (m and m.enabled and st) then
            return orig(level)
        end
        m.hits = m.hits + 1
        if st.sprinting then
            m.sprintHits = m.sprintHits + 1
        end
        if m.settings.mode == "Keep" and level > 0 then
            local mx, mz, spr = st.mx, st.mz, st.sprinting
            local r = orig(level)
            st.mx, st.mz, st.sprinting = mx, mz, spr
            return r
        end
        local was = st.sprinting
        local r = orig(level)
        if was and not st.sprinting then
            m.pending = true
        end
        return r
    end

    hookState.moreKBPostFn = function(st)
        local m = hookState.moreKBMod
        if not (m and m.enabled and m.pending) or st ~= Controller.state() then
            return
        end
        if st.sprinting then
            m.pending = false
            return
        end
        if m:canSprint(st) then
            st.sprinting = true
            m.pending = false
            m.resprints = m.resprints + 1
        end
    end

    function MoreKB.onDisable(self)
        self.pending = false
    end

    if not hookState.moreKBHooked then
        local origHit = Controller.onHit
        Controller.onHit = function(level, ...)
            local fn = hookState.moreKBHitFn
            if fn then
                local extra = table.pack(...)
                local ok, r = pcall(fn, function(l)
                    return origHit(l, table.unpack(extra, 1, extra.n))
                end, level)
                if ok then
                    return r
                end
            end
            return origHit(level, ...)
        end
        local origTick = Physics.tick
        Physics.tick = function(st, ...)
            local res = origTick(st, ...)
            local post = hookState.moreKBPostFn
            if post then
                pcall(post, st)
            end
            return res
        end
        hookState.moreKBHooked = true
    end
end

do
    local Scoreboard = register({
        name = "Scoreboard",
        category = "Visual",
        settings = {
            side = "Right",
            margin = 3,
        },
        base = {},
        wrote = {},
        conns = {},
        tag = function(self)
            return self.settings.side
        end,
    })
    Scoreboard.choices = { side = { "Right", "Left" } }

    function Scoreboard.gui(self)
        local g = self.screen
        if g and g.Parent then
            return g
        end
        local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
        g = pg and pg:FindFirstChild("Scoreboard")
        self.screen = g
        return g
    end

    function Scoreboard.restore(self)
        for f, x in pairs(self.base) do
            if f.Parent and self.wrote[f] and f.Position.X.Offset == self.wrote[f] then
                f.Position = UDim2.new(0, x, f.Position.Y.Scale, f.Position.Y.Offset)
            end
        end
        self.base, self.wrote = {}, {}
    end

    function Scoreboard.onRender(self)
        local g = self:gui()
        if not g then
            return
        end
        if self.settings.side ~= "Left" then
            if next(self.base) then
                self:restore()
            end
            return
        end
        local minX
        local frames = {}
        for _, f in ipairs(g:GetChildren()) do
            if f:IsA("GuiObject") then
                if not self.conns[f] then
                    self.conns[f] = f:GetPropertyChangedSignal("Position"):Connect(function()
                        local IS = getgenv().ISREAL
                        if self.enabled and IS and IS.modules.Scoreboard == self and self.wrote[f] ~= f.Position.X.Offset then
                            self:onRender()
                        end
                    end)
                end
                local x = f.Position.X.Offset
                if self.wrote[f] ~= x then
                    self.base[f] = x
                end
                if f.Visible and self.base[f] then
                    frames[#frames + 1] = f
                    if not minX or self.base[f] < minX then
                        minX = self.base[f]
                    end
                end
            end
        end
        if not minX then
            return
        end
        local shift = minX - clamp(self.settings.margin, 0, 200)
        for _, f in ipairs(frames) do
            local x = self.base[f] - shift
            if f.Position.X.Offset ~= x then
                f.Position = UDim2.new(0, x, f.Position.Y.Scale, f.Position.Y.Offset)
            end
            self.wrote[f] = x
        end
    end

    function Scoreboard.onDisable(self)
        for _, c in pairs(self.conns) do
            c:Disconnect()
        end
        self.conns = {}
        self:restore()
    end
end

do
    local AntiBlind = register({
        name = "AntiBlind",
        category = "Visual",
        settings = {},
        blind = false,
        hidden = 0,
    })

    function AntiBlind.box(self)
        local m = self.model
        if m and (m.Parent == workspace or m.Parent == nil) and #m:GetChildren() > 0 then
            return m
        end
        m = workspace:FindFirstChild("BlindBox")
        self.model = m
        return m
    end

    function AntiBlind.onRender(self)
        local st = Controller.state()
        local blind = st and st.effects and st.effects.blindness ~= nil or false
        local L = game:GetService("Lighting")
        if not blind then
            if self.blind then
                self.restoreFrames = 30
                hudDirty = true
            end
            self.blind = false
            if (self.restoreFrames or 0) > 0 and self.fog then
                self.restoreFrames = self.restoreFrames - 1
                if L.FogEnd >= 100000 then
                    L.FogStart, L.FogEnd, L.FogColor = self.fog[1], self.fog[2], self.fog[3]
                end
            elseif L.FogEnd < 100000 then
                self.fog = { L.FogStart, L.FogEnd, L.FogColor }
            end
            return
        end
        local m = self:box()
        if m then
            for _, p in ipairs(m:GetChildren()) do
                if p:IsA("BasePart") and p.Transparency ~= 1 then
                    p.Transparency = 1
                    self.hidden = self.hidden + 1
                end
            end
        end
        if not self.blind then
            self.blind = true
            hudDirty = true
        end
        if L.FogEnd < 100000 then
            L.FogStart = 0
            L.FogEnd = 100000
        end
    end

    function AntiBlind.onDisable(self)
        local m = self:box()
        if m then
            for _, p in ipairs(m:GetChildren()) do
                if p:IsA("BasePart") then
                    p.Transparency = 0
                end
            end
        end
        local st = Controller.state()
        local L = game:GetService("Lighting")
        if st and st.effects and st.effects.blindness ~= nil then
            L.FogStart = 0
            L.FogEnd = 5 * BLOCK
            L.FogColor = Color3.new(0, 0, 0)
        elseif L.FogEnd >= 100000 and self.fog then
            L.FogStart, L.FogEnd, L.FogColor = self.fog[1], self.fog[2], self.fog[3]
        end
        self.blind = false
        self.restoreFrames = 0
    end

    AntiBlind.tag = function(self)
        return self.blind and "blind" or nil
    end
end

---------------------------------------------------------------------------
-- module : NoHurtCam
---------------------------------------------------------------------------

do
    local NoHurtCam = register({
        name = "NoHurtCam",
        category = "Visual",
        settings = {},
    })

    hookState.hurtFn = function(orig, a, ...)
        if alive and NoHurtCam.enabled and a == Controller.anim() then
            return
        end
        return orig(a, ...)
    end

    if not hookState.hurtHooked then
        local orig = Anim.hurt
        hookState.animHurtOrig = orig
        hookState.hurtHooked = true
        Anim.hurt = function(a, ...)
            local fn = hookState.hurtFn
            if fn then
                return fn(orig, a, ...)
            end
            return orig(a, ...)
        end
    end

    function NoHurtCam.onEnable(self)
        local a = Controller.anim()
        if a then
            a.hurtTime = 0
        end
    end
end

---------------------------------------------------------------------------
-- module : FlagDetect
---------------------------------------------------------------------------

do
    local FlagDetect = register({
        name = "FlagDetect",
        category = "Visual",
        settings = {
            setbacks = true,
            freeze = true,
            fix = true,
            rejects = true,
            sound = true,
            duration = 3,
            maxSetback = 30,
            safeSpot = true,
            spotRange = 3.5,
            spotDrop = 5,
            catchUp = true,
            catchGap = 1.5,
            catchAfter = 0.5,
            catchStep = 0.4,
            catchGiveUp = 3,
        },
        flags = 0,
        catches = 0,
        cox = 0,
        coy = 0,
        coz = 0,
        toasts = {},
        last = {},
        tag = function(self)
            return tostring(self.flags)
        end,
    })

    local TweenService = game:GetService("TweenService")
    local GREY = Color3.fromRGB(143, 143, 143)
    local BODY = Color3.fromRGB(205, 205, 205)
    local BASE_BG = Color3.fromRGB(12, 10, 10)
    local KIND = { setback = "setback", freeze = "freeze", reject = "bed", test = "test" }
    local SLIDE = TweenInfo.new(0.35, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

    local function shadowLabel(parent, size, color, align)
        local sh = Instance.new("TextLabel")
        sh.BackgroundTransparency = 1
        sh.BorderSizePixel = 0
        sh.Font = Theme.font
        sh.TextSize = size
        sh.TextColor3 = Theme.shadow
        sh.TextTransparency = 0.15
        sh.TextXAlignment = align or Enum.TextXAlignment.Left
        sh.TextYAlignment = Enum.TextYAlignment.Center
        sh.ZIndex = 51
        sh.Parent = parent
        local l = sh:Clone()
        l.TextColor3 = color
        l.TextTransparency = 0
        l.ZIndex = 52
        l.Parent = parent
        return { l = l, sh = sh }
    end

    local function setLabel(p, text, x, y, w, h)
        p.l.Text, p.sh.Text = text, text
        p.l.Position = UDim2.fromOffset(x, y)
        p.sh.Position = UDim2.fromOffset(x + 1, y + 1)
        p.l.Size = UDim2.fromOffset(w, h)
        p.sh.Size = p.l.Size
    end

    function FlagDetect.resize(self, t)
        local s = HUD.scale or 1
        local pad = floor(10 * s)
        local strip = max(2, floor(2 * s))
        local barH = max(2, floor(2 * s))
        local hs, ts, bs = floor(16 * s), floor(12 * s), floor(14 * s)
        local tag = KIND[t.kind] or t.kind
        if t.count > 1 then
            tag = tag .. "  x" .. t.count
        end
        local headW = measure("You got flagged", hs, Theme.font)
        local tagW = measure(tag, ts, Theme.font)
        local bodyW = measure(t.text, bs, Theme.font)
        local inner = clamp(max(headW + tagW + floor(18 * s), bodyW), floor(200 * s), floor(380 * s))
        local w = inner + pad * 2 + strip
        local h = pad + hs + floor(3 * s) + bs + pad + barH
        t.w, t.h = w, h
        t.card.Size = UDim2.fromOffset(w, h)
        t.strip.Size = UDim2.new(0, strip, 1, 0)
        local x = strip + pad
        setLabel(t.head, "You got flagged", x, pad, inner, hs)
        setLabel(t.tag, tag, x, pad, inner, hs)
        setLabel(t.body, t.text, x, pad + hs + floor(3 * s), inner, bs)
        t.body.l.TextTruncate = Enum.TextTruncate.AtEnd
        t.track.Position = UDim2.new(0, strip, 1, -barH)
        t.track.Size = UDim2.new(1, -strip, 0, barH)
    end

    function FlagDetect.layout(self)
        local s = HUD.scale or 1
        local margin = floor(16 * s)
        local y = -margin
        for _, t in ipairs(self.toasts) do
            local goal = UDim2.new(1, -margin, 1, y)
            if t.fresh then
                t.fresh = false
                t.card.Position = UDim2.new(1, t.w + margin, 1, y)
            end
            TweenService:Create(t.card, SLIDE, { Position = goal }):Play()
            y = y - t.h - floor(6 * s)
        end
    end

    function FlagDetect.arm(self, t)
        local dur = clamp(self.settings.duration, 1, 10)
        t.expires = os.clock() + dur
        if t.barTween then
            t.barTween:Cancel()
        end
        t.bar.Size = UDim2.fromScale(1, 1)
        t.barTween = TweenService:Create(t.bar, TweenInfo.new(dur, Enum.EasingStyle.Linear), { Size = UDim2.fromScale(0, 1) })
        t.barTween:Play()
        t.card.BackgroundColor3 = Theme.dark
        TweenService:Create(t.card, TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { BackgroundColor3 = BASE_BG }):Play()
    end

    function FlagDetect.ping(self)
        if not self.settings.sound then
            return
        end
        local snd = Instance.new("Sound")
        snd.SoundId = "rbxasset://sounds/electronicpingshort.wav"
        snd.Volume = 0.5
        snd.Parent = gui
        snd:Play()
        game:GetService("Debris"):AddItem(snd, 2)
    end

    function FlagDetect.dismiss(self, t)
        for i, o in ipairs(self.toasts) do
            if o == t then
                table.remove(self.toasts, i)
                break
            end
        end
        if t.barTween then
            t.barTween:Cancel()
        end
        local tw = TweenService:Create(t.card, TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
            Position = t.card.Position + UDim2.fromOffset(t.w + 40, 0),
        })
        tw.Completed:Connect(function()
            t.card:Destroy()
        end)
        tw:Play()
        self:layout()
    end

    function FlagDetect.toast(self, kind, text)
        for _, t in ipairs(self.toasts) do
            if t.kind == kind then
                t.count = t.count + 1
                t.text = text
                self:resize(t)
                self:arm(t)
                self:layout()
                self:ping()
                return
            end
        end
        local card = Instance.new("Frame")
        card.Name = "FlagToast"
        card.AnchorPoint = Vector2.new(1, 1)
        card.BackgroundColor3 = BASE_BG
        card.BackgroundTransparency = 0.25
        card.BorderSizePixel = 0
        card.ClipsDescendants = true
        card.ZIndex = 50
        local strip = Instance.new("Frame")
        strip.BackgroundColor3 = Theme.red
        strip.BorderSizePixel = 0
        strip.ZIndex = 51
        strip.Parent = card
        local track = Instance.new("Frame")
        track.BackgroundColor3 = Theme.shadow
        track.BackgroundTransparency = 0.2
        track.BorderSizePixel = 0
        track.ZIndex = 51
        track.Parent = card
        local bar = Instance.new("Frame")
        bar.BackgroundColor3 = Theme.red
        bar.BorderSizePixel = 0
        bar.ZIndex = 52
        bar.Parent = track
        local s = HUD.scale or 1
        local t = {
            card = card, strip = strip, track = track, bar = bar,
            kind = kind, text = text, count = 1, fresh = true,
            head = shadowLabel(card, floor(16 * s), Theme.red),
            tag = shadowLabel(card, floor(12 * s), GREY, Enum.TextXAlignment.Right),
            body = shadowLabel(card, floor(14 * s), BODY),
        }
        self:resize(t)
        card.Parent = gui
        table.insert(self.toasts, 1, t)
        while #self.toasts > 4 do
            self:dismiss(self.toasts[#self.toasts])
        end
        self:arm(t)
        self:layout()
        self:ping()
    end

    function FlagDetect.onRender(self)
        if self.rejectPending then
            self.rejectPending = false
            self:flag("reject", "Bed break rejected by the server")
        end
        local now = os.clock()
        for i = #self.toasts, 1, -1 do
            local t = self.toasts[i]
            if now >= t.expires then
                self:dismiss(t)
            end
        end
    end

    function FlagDetect.flag(self, kind, text)
        if not (self.enabled and alive) then
            return
        end
        local now = os.clock()
        if now - (self.last[kind] or -10) < 1.5 then
            return
        end
        self.last[kind] = now
        self.flags = self.flags + 1
        hudDirty = true
        self:toast(kind, text)
    end

    local SPOT_RING = {}
    do
        for dx = -4, 4 do
            for dz = -4, 4 do
                SPOT_RING[#SPOT_RING + 1] = { dx, dz, dx * dx + dz * dz }
            end
        end
        table.sort(SPOT_RING, function(p, q)
            return p[3] < q[3]
        end)
    end

    local function standable(cx, cy, cz)
        return isSolid(cx, cy, cz) and isAir(cx, cy + 1, cz) and isAir(cx, cy + 2, cz)
    end

    function FlagDetect.bestSpot(self, x, y, z)
        if not self.settings.safeSpot then
            return nil
        end
        local range = clamp(self.settings.spotRange or 3.5, 0, 4)
        local drop = clamp(self.settings.spotDrop or 5, 0, 10)
        if range <= 0 and drop <= 0 then
            return nil
        end
        local fx, fy, fz = floor(x), floor(y), floor(z)
        if standable(fx, fy - 1, fz) and y - fy < 0.3 then
            return nil
        end
        local bestX, bestY, bestZ, bestScore
        for _, ring in ipairs(SPOT_RING) do
            local cx, cz = fx + ring[1], fz + ring[2]
            local px, pz = cx + 0.5, cz + 0.5
            local flat = sqrt((px - x) ^ 2 + (pz - z) ^ 2)
            if flat <= range then
                for cy = fy + 2, fy - (floor(drop) + 1), -1 do
                    if standable(cx, cy, cz) then
                        local py = cy + 1
                        local dy = y - py
                        if dy <= drop and dy >= -2.5 then
                            local score = abs(dy) * 2 + flat
                            if not bestScore or score < bestScore then
                                bestX, bestY, bestZ, bestScore = px, py, pz, score
                            end
                        end
                        break
                    end
                end
            end
        end
        if not bestX then
            return nil
        end
        return bestX, bestY, bestZ
    end

    function FlagDetect.onTeleport(self, x, y, z)
        self:catchStop()
        if not self.settings.setbacks then
            return
        end
        local st = Controller.state()
        local d = (type(x) == "number" and type(y) == "number" and type(z) == "number")
            and sqrt((x - st.x) ^ 2 + (y - st.y) ^ 2 + (z - st.z) ^ 2) or 0
        if d > self.settings.maxSetback then
            return
        end
        self:flag("setback", string.format("Setback: teleported %.1f blocks back", d))
        if self.settings.fix and type(y) == "number" then
            self.pendingSpot = { x, y, z, os.clock() }
        end
    end

    function FlagDetect.catchBusy(self)
        local nf = hookState.nofallMod
        local hj = hookState.highJumpMod
        local fl = hookState.fakeLagMod
        local rm = hookState.reachMod
        local dg = hookState.dodgeMod
        local av = hookState.antiVoidMod
        local rbm = hookState.remoteBuyMod
        if rbm and (rbm.offX ~= 0 or rbm.offZ ~= 0 or os.clock() - (rbm.doneAt or -10) < 1.5) then
            return true
        end
        local fly = hookState.flyMod
        local ff = hookState.fireballFlyMod
        if (fly and fly.enabled) or (ff and ff.enabled and (ff.boostLeft or 0) > 0) then
            return true
        end
        if hookState.landHold or (hookState.landReleasedAt
            and os.clock() - hookState.landReleasedAt < 1.5) then
            return true
        end
        return (nf and ((nf.held or 0) > 0 or os.clock() - (nf.releasedAt or -10) < 1.5))
            or (hj and (hj.held or 0) > 0)
            or (av and ((av.held or 0) > 0 or os.clock() - (av.releasedAt or -10) < 1.5))
            or (fl and fl.enabled and fl.holding)
            or (rm and rm.enabled and (rm.offX * rm.offX + rm.offZ * rm.offZ) > 0.01)
            or (dg and dg.enabled and (dg.offX * dg.offX + dg.offZ * dg.offZ) > 0.01)
            or (hookState.combatReachMod and hookState.combatReachMod.enabled and (hookState.combatReachMod.offX ^ 2 + hookState.combatReachMod.offZ ^ 2) > 0.01)
            or (hookState.nukerMod and hookState.nukerMod.enabled and (hookState.nukerMod.offX ^ 2 + hookState.nukerMod.offY ^ 2 + hookState.nukerMod.offZ ^ 2) > 0.01)
    end

    function FlagDetect.catchStop(self)
        self.catching = false
        self.cox, self.coy, self.coz = 0, 0, 0
    end

    function FlagDetect.catchCheck(self, x, y, z, now)
        local s = self.settings
        if not (self.enabled and alive and s.catchUp) or LocalPlayer:GetAttribute("Dead") == true then
            self:catchStop()
            return false
        end
        local st = Controller.state()
        if self.catching then
            local rx, ry, rz = x - (st.x + self.cox), y - (st.y + self.coy), z - (st.z + self.coz)
            local done = self.cox * self.cox + self.coy * self.coy + self.coz * self.coz < 0.0004
            if done then
                self:catchStop()
                self.caught = (self.caught or 0) + 1
                return false
            end
            if now - (self.catchAt or now) > clamp(s.catchGiveUp, 1, 10) then
                self:catchStop()
                self.catchFails = (self.catchFails or 0) + 1
                if s.fix then
                    local tx, ty, tz = x, y, z
                    local sx, sy, sz = self:bestSpot(x, y, z)
                    if sx then
                        tx, ty, tz = sx, sy, sz
                    end
                    st.x, st.y, st.z = tx, ty, tz
                    st.mx, st.my, st.mz = 0, 0, 0
                    st.fallDistance = 0
                    st.landedFrom = 0
                    local fly = Modules.Fly
                    if fly and fly.enabled then
                        fly.holdY = ty
                    end
                    self.fixes = (self.fixes or 0) + 1
                end
                return true
            end
            self.catchLag = sqrt(rx * rx + ry * ry + rz * rz)
            return true
        end
        if self:catchBusy() then
            self.gapSince = nil
            return false
        end
        local gap = sqrt((x - st.x) ^ 2 + (y - st.y) ^ 2 + (z - st.z) ^ 2)
        if gap < clamp(s.catchGap, 0.5, 10) or gap > 11 then
            self.gapSince = nil
            return false
        end
        self.gapSince = self.gapSince or now
        if now - self.gapSince < clamp(s.catchAfter, 0.2, 3) then
            return false
        end
        if now - (self.srvMovedAt or now) < clamp(s.catchAfter, 0.2, 3) then
            return false
        end
        self.catching = true
        self.catchAt = now
        self.cox, self.coy, self.coz = x - st.x, y - st.y, z - st.z
        self.catches = self.catches + 1
        hudDirty = true
        return true
    end

    function FlagDetect.catchTick(self)
        if not self.catching then
            return
        end
        local d = sqrt(self.cox * self.cox + self.coy * self.coy + self.coz * self.coz)
        local step = clamp(self.settings.catchStep, 0.05, 1)
        if d <= step then
            self.cox, self.coy, self.coz = 0, 0, 0
        else
            local k = (d - step) / d
            self.cox, self.coy, self.coz = self.cox * k, self.coy * k, self.coz * k
        end
    end

    function FlagDetect.onSnapshot(self, x, y, z)
        local now = os.clock()
        local lx, ly, lz = self.srvX, self.srvY, self.srvZ
        if not lx or (x - lx) ^ 2 + (y - ly) ^ 2 + (z - lz) ^ 2 > 0.0025 then
            self.srvMovedAt = now
        end
        self.srvX, self.srvY, self.srvZ = x, y, z
        if self:catchCheck(x, y, z, now) then
            return
        end
        if not self.settings.freeze then
            return
        end
        local mam = hookState.midAirMod
        if mam and (mam.anchor or hookState.midAirThin or hookState.midAirGhostOn) then
            self.frozen = false
            return
        end
        local st = Controller.state()
        local gap = sqrt((x - st.x) ^ 2 + (y - st.y) ^ 2 + (z - st.z) ^ 2)
        if gap < 2 then
            self.frozen = false
            return
        end
        if not st.onGround or self:catchBusy() then
            return
        end
        if gap > 4 and now - (self.srvMovedAt or now) > 1 and not self.frozen then
            self.frozen = true
            self:flag("freeze", string.format("Server froze you %.1f blocks back", gap))
            if self.enabled and alive and self.settings.fix and LocalPlayer:GetAttribute("Dead") ~= true then
                local tx, ty, tz = x, y, z
                local sx, sy, sz = self:bestSpot(x, y, z)
                if sx then
                    tx, ty, tz = sx, sy, sz
                    self.spots = (self.spots or 0) + 1
                end
                st.x, st.y, st.z = tx, ty, tz
                st.mx, st.my, st.mz = 0, 0, 0
                st.fallDistance = 0
                st.landedFrom = 0
                st.onGround = true
                self.fixes = (self.fixes or 0) + 1
                self.frozen = false
            end
        end
    end

    hookState.flagDetectMod = FlagDetect
    if not hookState.flagDetectConns then
        hookState.flagDetectConns = {
            Remotes.Teleport.OnClientEvent:Connect(function(x, y, z)
                local m = hookState.flagDetectMod
                if m then
                    pcall(m.onTeleport, m, x, y, z)
                end
            end),
            Remotes.Snapshot.OnClientEvent:Connect(function(b)
                local m = hookState.flagDetectMod
                if not m or typeof(b) ~= "buffer" then
                    return
                end
                local id = LocalPlayer.UserId
                for i = 0, buffer.len(b) - 31, 31 do
                    if buffer.readf64(b, i) == id then
                        pcall(m.onSnapshot, m, buffer.readf32(b, i + 8), buffer.readf32(b, i + 12), buffer.readf32(b, i + 16))
                        return
                    end
                end
            end),
        }
    end

    function FlagDetect.onEnable(self)
        self.nukerRejects = Nuker.rejects
        self.frozen = false
    end

    function FlagDetect.onTick(self)
        self:catchTick()
        local pend = self.pendingSpot
        if pend then
            self.pendingSpot = nil
            if self.enabled and alive and self.settings.fix and LocalPlayer:GetAttribute("Dead") ~= true
                and os.clock() - pend[4] < 0.5 then
                local st = Controller.state()
                local near = (st.x - pend[1]) ^ 2 + (st.y - pend[2]) ^ 2 + (st.z - pend[3]) ^ 2 < 4
                local sx, sy, sz = self:bestSpot(pend[1], pend[2], pend[3])
                if near and sx then
                    st.x, st.y, st.z = sx, sy, sz
                    st.mx, st.my, st.mz = 0, 0, 0
                    st.fallDistance = 0
                    st.landedFrom = 0
                    st.onGround = true
                    local fly = Modules.Fly
                    if fly and fly.enabled then
                        fly.holdY = sy
                    end
                    self.spots = (self.spots or 0) + 1
                    self.fixes = (self.fixes or 0) + 1
                end
            end
        end
        if self.settings.rejects and Nuker.rejects > (self.nukerRejects or 0) then
            self.rejectPending = true
        end
        self.nukerRejects = Nuker.rejects
    end

    function FlagDetect.onDisable(self)
        for _, t in ipairs(self.toasts) do
            if t.barTween then
                t.barTween:Cancel()
            end
            t.card:Destroy()
        end
        table.clear(self.toasts)
    end
end

---------------------------------------------------------------------------
-- drivers
---------------------------------------------------------------------------

local guard = {}
getgenv().ISREAL_TOKEN = guard
if not getgenv().BRUTALITY_QOT then
    local qot = queue_on_teleport or queueonteleport
    if qot then
        getgenv().BRUTALITY_QOT = true
        pcall(qot, [[
if not game:IsLoaded() then game.Loaded:Wait() end
local lp = game:GetService("Players").LocalPlayer
lp:WaitForChild("PlayerScripts"):WaitForChild("Client", 60)
local t0 = os.clock()
while not workspace:FindFirstChild("Villagers") and os.clock() - t0 < 60 do task.wait(0.25) end
task.wait(2)
if not getgenv().ISREAL and not getgenv().BRUTALITY_LOADING then
    getgenv().BRUTALITY_LOADING = true
    pcall(function() loadstring(readfile("isreal/isreal.luau"), "=isreal")() end)
    getgenv().BRUTALITY_LOADING = nil
end
]])
    end
end

local function eachEnabled(fnName)
    local prof = hookState.prof
    for _, mod in ipairs(ModuleOrder) do
        if mod.enabled and mod[fnName] then
            local t0 = prof and os.clock()
            local ok, err = pcall(mod[fnName], mod)
            if prof then
                local key = mod.name .. "." .. fnName
                local e = prof[key]
                if not e then
                    e = { 0, 0, 0 }
                    prof[key] = e
                end
                local dt = os.clock() - t0
                e[1] += dt
                e[2] += 1
                if dt > e[3] then
                    e[3] = dt
                end
            end
            if not ok then
                warn("[Brutality] " .. mod.name .. "." .. fnName .. ": " .. tostring(err))
                setEnabled(mod, false)
            end
        end
    end
end

installMoveHook()
installBodyRotation()
installInputHook()
installSpeedHook()
installHandHook()
installVelocityHook()

do
    local okV, Villagers = pcall(require, ClientFolder:FindFirstChild("Villagers"))
    if okV and type(Villagers) == "table" and type(Villagers.build) == "function" then
        if hookState.villagerConn then
            pcall(function() hookState.villagerConn:Disconnect() end)
        end
        local missingSince
        hookState.villagerConn = RunService.Heartbeat:Connect(function()
            if workspace:FindFirstChild("Villagers") then
                missingSince = nil
                return
            end
            local now = os.clock()
            missingSince = missingSince or now
            if now - missingSince > 2 then
                missingSince = now
                pcall(Villagers.build)
            end
        end)
    end
end

do
    local Spider = register({
        name = "Spider",
        category = "Movement",
        key = nil,
        settings = {
            mode = "Hypixel",
            maxKick = 1.3,
            clearance = 0.5,
            onlyMoving = true,
        },
        climbs = 0,
        tag = function(self)
            return "Hypixel"
        end,
    })
    Spider.choices = { mode = { "Hypixel" } }
    hookState.spiderMod = Spider

    hookState.spiderFn = function(st)
        local m = hookState.spiderMod
        if not (m and m.enabled) or st ~= Controller.state() then
            return
        end
        if st.onGround then
            m.groundY = st.y
        end
        if hookState.spiderAir and (st.onGround or (st.my or 0) <= 0) then
            hookState.spiderAir = nil
        end
        if not st.collidedH or st.flying then
            return
        end
        local fly = hookState.flyMod
        if fly and fly.enabled then
            return
        end
        local s = m.settings
        if s.onlyMoving then
            local input = hookState.physInput
            if not (type(input) == "table" and ((input.forward or 0) ~= 0 or (input.strafe or 0) ~= 0)) then
                return
            end
        end
        if st.sneaking or not st.onGround then
            return
        end
        local h = m:wallHeight(st)
        if not h or h < 1.01 then
            return
        end
        local v = m.kickFor(h + clamp(s.clearance, 0, 1), clamp(s.maxKick, 0.42, 1.3))
        if v and st.my < v then
            st.my = v
            hookState.spiderAir = true
            m.climbs = m.climbs + 1
            m.lastClimb = os.clock()
            m.lastRise = h
        elseif not v then
            m.tooTall = (m.tooTall or 0) + 1
        end
    end

    function Spider.kickFor(rise, cap)
        local function peak(v)
            local y, top = 0, 0
            for _ = 1, 80 do
                y = y + v
                if y > top then
                    top = y
                end
                v = (v - 0.08) * 0.98
                if v <= 0 then
                    break
                end
            end
            return top
        end
        if peak(cap) < rise then
            return nil
        end
        local lo, hi = 0.05, cap
        for _ = 1, 20 do
            local mid = (lo + hi) * 0.5
            if peak(mid) >= rise then
                hi = mid
            else
                lo = mid
            end
        end
        return hi
    end

    function Spider.wallHeight(self, st)
        local hw = Physics.HALF_W + 0.05
        local fy = floor(st.y + 0.001)
        local best
        local seen = {}
        for _, o in ipairs({ { hw, 0 }, { -hw, 0 }, { 0, hw }, { 0, -hw } }) do
            local cx, cz = floor(st.x + o[1]), floor(st.z + o[2])
            local key = cx * 4096 + cz
            if not seen[key] and (cx ~= floor(st.x) or cz ~= floor(st.z)) then
                seen[key] = true
                if isSolid(cx, fy, cz) or isSolid(cx, fy + 1, cz) then
                    local top = fy
                    while (isSolid(cx, top, cz) or isSolid(cx, top + 1, cz)) and top - fy < 12 do
                        top = top + 1
                    end
                    while not isSolid(cx, top - 1, cz) and top > fy do
                        top = top - 1
                    end
                    if isAir(cx, top, cz) and isAir(cx, top + 1, cz) then
                        local h = top - st.y
                        if not best or h > best then
                            best = h
                        end
                    end
                end
            end
        end
        return best
    end

    if not hookState.spiderHooked then
        local orig = Physics.tick
        Physics.tick = function(st, ...)
            local res = orig(st, ...)
            local fn = hookState.spiderFn
            if fn then
                pcall(fn, st)
            end
            return res
        end
        hookState.spiderHooked = true
    end
end

do
    local Step = register({
        name = "Step",
        category = "Movement",
        key = nil,
        settings = {
            mode = "Instant",
            height = 1,
            clearance = 0.05,
            onlyMoving = true,
        },
        steps = 0,
        tag = function(self)
            return self.settings.mode
        end,
    })
    Step.choices = { mode = { "Instant", "Jump" } }
    hookState.stepMod = Step

    function Step.allowed(self, st)
        if st.sneaking or st.flying or st.inWater or st.inLava or st.climbable then
            return false
        end
        local fly = hookState.flyMod
        if fly and fly.enabled then
            return false
        end
        if self.settings.onlyMoving then
            local input = hookState.physInput
            if not (type(input) == "table" and ((input.forward or 0) ~= 0 or (input.strafe or 0) ~= 0)) then
                return false
            end
        end
        return true
    end

    function Step.ledge(self, st)
        local hw = Physics.HALF_W + 0.05
        local fy = floor(st.y + 0.001)
        local best
        for _, o in ipairs({ { hw, 0 }, { -hw, 0 }, { 0, hw }, { 0, -hw } }) do
            local cx, cz = floor(st.x + o[1]), floor(st.z + o[2])
            if (cx ~= floor(st.x) or cz ~= floor(st.z)) and isSolid(cx, fy, cz) then
                local top = fy + 1
                if isAir(cx, top, cz) and isAir(cx, top + 1, cz) then
                    local h = top - st.y
                    if h > Physics.STEP and (not best or h < best) then
                        best = h
                    end
                end
            end
        end
        return best
    end

    hookState.stepPreFn = function(st)
        local m = hookState.stepMod
        if st ~= Controller.state() then
            return
        end
        if not (m and m.enabled and m.settings.mode == "Instant" and m:allowed(st)) then
            st.stepH = nil
            return
        end
        st.stepH = clamp(m.settings.height, Physics.STEP, 2.5)
        m.preY = st.onGround and st.y or nil
    end

    hookState.stepPostFn = function(st)
        local m = hookState.stepMod
        if not (m and m.enabled) or st ~= Controller.state() then
            return
        end
        local s = m.settings
        if s.mode == "Instant" then
            if m.preY and st.onGround and st.y - m.preY > Physics.STEP + 0.01 then
                m.steps = m.steps + 1
                m.lastRise = st.y - m.preY
            end
            m.preY = nil
            return
        end
        if not (st.onGround and st.collidedH and m:allowed(st)) then
            return
        end
        local h = m:ledge(st)
        if not h or h > clamp(s.height, Physics.STEP, 2.5) + 0.001 then
            return
        end
        local v = hookState.spiderMod and hookState.spiderMod.kickFor(h + clamp(s.clearance, 0, 0.5), 0.6)
        if v and (st.my or 0) < v then
            st.my = v
            m.steps = m.steps + 1
            m.lastRise = h
        end
    end

    function Step.onDisable(self)
        local st = Controller.state()
        if st then
            st.stepH = nil
        end
        self.preY = nil
    end

    if not hookState.stepHooked then
        local orig = Physics.tick
        Physics.tick = function(st, ...)
            local pre = hookState.stepPreFn
            if pre then
                pcall(pre, st)
            end
            local res = orig(st, ...)
            local post = hookState.stepPostFn
            if post then
                pcall(post, st)
            end
            return res
        end
        hookState.stepHooked = true
    end
end

do
    local AutoQueue = register({
        name = "AutoQueue",
        category = "World",
        key = nil,
        settings = {
            mode = "solo",
            delay = 3,
            retry = 15,
            lobbyOff = true,
            matchOff = true,
        },
        tag = function(self)
            return self.settings.mode
        end,
    })
    AutoQueue.choices = { mode = { "solo", "doubles", "threes", "fours" } }
    hookState.autoQueueMod = AutoQueue

    local LOBBY_KEEP = { AutoQueue = true }

    hookState.lobbyHoldFn = function()
        local now = os.clock()
        if now < (AutoQueue.holdNext or 0) then
            return
        end
        AutoQueue.holdNext = now + 0.25
        local inLobby = hookState.inHubLobby()
        local hold = AutoQueue.settings.lobbyOff and inLobby
        for _, mod in ipairs(ModuleOrder) do
            local held
            if mod == AutoQueue then
                held = AutoQueue.settings.matchOff and not inLobby
            else
                held = hold and not LOBBY_KEEP[mod.name]
            end
            if held then
                if mod.enabled then
                    mod.lobbyHeld = true
                    setEnabled(mod, false)
                end
            elseif mod.lobbyHeld then
                mod.lobbyHeld = nil
                setEnabled(mod, true)
            end
        end
    end

    local function fire(self, why)
        self.lastFire = os.clock()
        self.fires = (self.fires or 0) + 1
        self.lastWhy = why
        local mode = self.settings.mode
        task.spawn(function()
            pcall(setthreadidentity, 2)
            pcall(Inv.act, "play", mode)
        end)
    end

    function AutoQueue.onEnable(self)
        self.since = os.clock()
        self.lastFire = nil
    end

    function AutoQueue.onRender(self)
        local s = self.settings
        local now = os.clock()
        if not hookState.inHubLobby() then
            self.since = now
            return
        end
        if now - (self.since or now) < clamp(s.delay, 0, 30) then
            return
        end
        if self.lastFire and now - self.lastFire < clamp(s.retry, 5, 120) then
            return
        end
        fire(self, "lobby")
    end
end

do
    local RemoteBuy = register({
        name = "RemoteBuy",
        category = "World",
        key = nil,
        settings = {
            item = "fireball",
            count = 1,
            maxRange = 200,
            voidLimit = 4.5,
            standoff = 6,
            burst = 8,
            burstStep = 1,
            step = 0.4,
            auto = true,
        },
        offX = 0,
        offZ = 0,
        debt = 0,
        queue = {},
        bought = 0,
        refused = 0,
        tag = function(self)
            return string.format("%s | %d", self.settings.item, self.bought)
        end,
    })
    RemoteBuy.choices = { item = { "fireball", "water_bucket", "wool", "tnt", "golden_apple", "ender_pearl", "bridge_egg", "jump_potion", "speed_potion" } }
    hookState.remoteBuyMod = RemoteBuy

    function RemoteBuy.request(self, id, n)
        if #self.queue >= 16 then
            return false
        end
        for _ = 1, clamp(floor(n or 1), 1, 16) do
            self.queue[#self.queue + 1] = id
        end
        self.queuedAt = os.clock()
        return true
    end

    function RemoteBuy.shop(self, st)
        if self.villagers == nil then
            local okV, V = pcall(require, ClientFolder:FindFirstChild("Villagers"))
            self.villagers = okV and V or false
        end
        if not self.villagers then
            return nil
        end
        local best, bd
        for _, e in ipairs(self.villagers.entities()) do
            if e.kind == "shop" and e.x then
                local d = sqrt((e.x - st.x) ^ 2 + (e.z - st.z) ^ 2)
                if not bd or d < bd then
                    best, bd = e, d
                end
            end
        end
        return best, bd
    end

    function RemoteBuy.plan(self, st, shop, dist)
        local s = self.settings
        local stand = clamp(s.standoff, 2, 7.5)
        local len = dist - stand
        if len <= 0 then
            return true, 0, 0
        end
        local ux, uz = (shop.x - st.x) / dist, (shop.z - st.z) / dist
        local fy = floor(st.y)
        local function ground(t)
            local x, z = floor(st.x + ux * t), floor(st.z + uz * t)
            for y = fy - 1, fy - 4, -1 do
                if isSolid(x, y, z) then
                    return true
                end
            end
            return false
        end
        local burst = clamp(s.burst, 0, 12)
        local bstep, step = clamp(s.burstStep, 0.1, 1.5), clamp(s.step, 0.1, 1)
        local t, ticks, run, worst, debt = 0, 0, 0, 0, 0
        while t < len do
            local lim = debt < burst and bstep or step
            t = math.min(len, t + lim)
            debt = max(0, debt + lim - step)
            ticks = ticks + 1
            if ground(t) then
                run = 0
            else
                run = run + 1
                worst = max(worst, run)
            end
        end
        run = 0
        local back = len
        while back > 0 do
            back = max(0, back - step)
            if ground(back) then
                run = 0
            else
                run = run + 1
                worst = max(worst, run)
            end
        end
        return worst * 0.05 <= clamp(s.voidLimit, 1, 5.5), ticks, worst
    end

    function RemoteBuy.onEnable(self)
        local id = self.settings.item
        self:request(id, self.settings.count)
        self.manual = true
    end

    function RemoteBuy.onDisable(self)
        self.manual = nil
    end

    function RemoteBuy.fire(self, id)
        self.busy = true
        local tail = "_" .. id
        local function have()
            local n = 0
            for i = 1, 45 do
                local sl = Inv.slots[i]
                if sl and (sl.key == id or sl.key:sub(-#tail) == tail) then
                    n = n + (sl.count or 1)
                end
            end
            return n
        end
        local before = have()
        task.spawn(function()
            pcall(setthreadidentity, 2)
            pcall(Inv.act, "buy", id)
            local t0 = os.clock()
            local got = false
            while os.clock() - t0 < 1 do
                task.wait(0.05)
                if have() > before then
                    got = true
                    break
                end
            end
            if got then
                self.bought = self.bought + 1
            else
                self.refused = self.refused + 1
            end
            hudDirty = true
            self.busy = false
        end)
    end

    function RemoteBuy.onTick(self)
        local s = self.settings
        local st = Controller.state()
        local now = os.clock()
        self.debt = max(0, self.debt - clamp(s.step, 0.1, 1))
        local wantX, wantZ = 0, 0
        local shop, dist = nil, nil
        local active = #self.queue > 0 and LocalPlayer:GetAttribute("Dead") ~= true and inGame()
            and now >= (self.pauseUntil or 0)
        if active then
            shop, dist = self:shop(st)
            if shop and dist > 7 and not self.tripOk then
                local ok, ticks, worst = self:plan(st, shop, dist)
                self.lastPlan = string.format("dist %.1f out %d ticks, longest void %.2fs", dist, ticks, worst * 0.05)
                if ok then
                    self.tripOk = true
                    self.tripEnd = now + ticks * 0.05 + 3
                else
                    self.voidRefused = (self.voidRefused or 0) + 1
                    shop = nil
                end
            end
            if not shop or dist > clamp(s.maxRange, 8, 400) then
                self.tooFar = (self.tooFar or 0) + 1
                table.clear(self.queue)
                active = false
            elseif dist > 7 then
                local stand = clamp(s.standoff, 2, 7.5)
                local k = (dist - stand) / dist
                wantX, wantZ = (shop.x - st.x) * k, (shop.z - st.z) * k
            end
        end
        local dx, dz = wantX - self.offX, wantZ - self.offZ
        local d = sqrt(dx * dx + dz * dz)
        if d > 1e-4 then
            local lim = clamp(s.step, 0.1, 1)
            if self.debt < clamp(s.burst, 0, 12) then
                lim = clamp(s.burstStep, 0.1, 1.5)
            end
            local k = d > lim and lim / d or 1
            local mx, mz = dx * k, dz * k
            self.offX, self.offZ = self.offX + mx, self.offZ + mz
            self.debt = self.debt + sqrt(mx * mx + mz * mz)
            hookState.spendOffset(sqrt(mx * mx + mz * mz))
            d = d - sqrt(mx * mx + mz * mz)
        end
        if abs(self.offX) < 1e-3 and abs(self.offZ) < 1e-3 and self.offX ~= 0 then
            self.offX, self.offZ = 0, 0
            self.doneAt = now
        end
        if not active and self.offX == 0 and self.offZ == 0 then
            self.tripOk, self.tripEnd = nil, nil
        end
        if not active or self.busy then
            if not active and self.manual and #self.queue == 0 and self.offX == 0 and self.offZ == 0 and not self.busy then
                self.manual = nil
                setEnabled(self, false)
            end
            return
        end
        local sx, sz = self.srvX, self.srvZ
        local okNear = dist <= 7
        if not okNear and d <= 0.05 and sx and now - (self.srvAt or 0) < 0.5 then
            okNear = sqrt((shop.x - sx) ^ 2 + (shop.z - sz) ^ 2) <= 7.5
        end
        if okNear then
            local id = table.remove(self.queue, 1)
            self:fire(id)
        elseif now > max((self.queuedAt or now) + 8, self.tripEnd or 0) then
            self.timeouts = (self.timeouts or 0) + 1
            table.clear(self.queue)
        end
    end

    if not hookState.remoteBuyConns then
        hookState.remoteBuyConns = {
            Remotes.Snapshot.OnClientEvent:Connect(function(b)
                local m = hookState.remoteBuyMod
                if not m or typeof(b) ~= "buffer" then
                    return
                end
                local uid = LocalPlayer.UserId
                for i = 0, buffer.len(b) - 31, 31 do
                    if buffer.readf64(b, i) == uid then
                        m.srvX, m.srvZ, m.srvAt = buffer.readf32(b, i + 8), buffer.readf32(b, i + 16), os.clock()
                        return
                    end
                end
            end),
            Remotes.Teleport.OnClientEvent:Connect(function()
                local m = hookState.remoteBuyMod
                if m and (m.offX ~= 0 or m.offZ ~= 0) then
                    m.offX, m.offZ = 0, 0
                    m.lags = (m.lags or 0) + 1
                    m.pauseUntil = os.clock() + 2
                    m.doneAt = os.clock()
                    table.clear(m.queue)
                end
            end),
        }
    end
end

do
    local FireballFly = register({
        name = "FireballFly",
        category = "Movement",
        key = nil,
        settings = {
            speed = 1,
            ticks = 60,
            rate = 0.5,
            burst = 11,
            airLimit = 4.5,
            flat = true,
            height = 1,
            lift = 0.6,
            pitch = 75,
            blastDist = 0,
            noDmg = true,
            edgeDist = 1.85,
            kbMin = 0.02,
            autoOff = true,
            buy = true,
            keep = 2,
        },
        flights = 0,
        tag = function(self)
            return string.format("%.1f/%.1f x%d", self.settings.speed, self.settings.rate, self.settings.ticks)
        end,
    })
    hookState.fireballFlyMod = FireballFly

    hookState.fireballFlyKbFn = function(x, y, z, add)
        local ff = FireballFly
        if not (alive and ff.enabled) or type(y) ~= "number" then
            return
        end
        if ff.stage == "wait" and y >= clamp(ff.settings.kbMin, 0, 2) then
            ff.kbAt = os.clock()
        end
    end

    function FireballFly.onEnable(self)
        self.stage, self.kbAt, self.boostLeft, self.launched = nil, nil, 0, nil
    end

    function FireballFly.onDisable(self)
        self.stage, self.kbAt, self.boostLeft = nil, nil, 0
    end

    function FireballFly.onTick(self)
        local s = self.settings
        local st = Controller.state()
        local now = os.clock()
        local hj = hookState.highJumpMod
        if LocalPlayer:GetAttribute("Dead") == true then
            self.stage, self.boostLeft = nil, 0
            return
        end
        if s.buy and hj and not self.stage then
            pcall(hj.buyTick, hj, st, now, "fireball", s.keep)
        end
        if self.boostLeft > 0 then
            if self.lastX then
                local step = sqrt((st.x - self.lastX) ^ 2 + (st.z - self.lastZ) ^ 2)
                self.bucket = max(0, (self.bucket or 0) + step - clamp(s.rate, 0.1, 1))
            end
            self.lastX, self.lastZ = st.x, st.z
            local rate = clamp(s.rate, 0.1, 1)
            local v = math.min(clamp(s.speed, 0.2, 6), rate + max(0, clamp(s.burst, 0, 20) - (self.bucket or 0)))
            if v < s.speed - 1e-6 then
                self.governed = (self.governed or 0) + 1
            end
            local r = math.rad(st.yaw or 0)
            st.mx, st.mz = -math.sin(r) * v, math.cos(r) * v
            if s.flat and self.flatY then
                st.my = clamp(self.flatY - st.y, -0.4, 0.42)
            end
            if self.boostLeft == 1 and now - (self.takeoffAt or now) < clamp(s.airLimit, 1, 5.5) then
                local fx, fz = floor(st.x), floor(st.z)
                local ground = false
                for y = floor(st.y) - 1, floor(st.y) - 4, -1 do
                    if isSolid(fx, y, fz) then
                        ground = true
                        break
                    end
                end
                if not ground then
                    self.extended = (self.extended or 0) + 1
                    return
                end
            end
            self.boostLeft = self.boostLeft - 1
            return
        end
        if self.launched and st.onGround then
            self.launched = nil
            self.flights = self.flights + 1
            local hp = LocalPlayer:GetAttribute("Health")
            if self.hpAtLaunch and hp then
                self.lastDmg = self.hpAtLaunch - hp
                self.dmgLog = self.dmgLog or {}
                table.insert(self.dmgLog, 1, string.format("%.0f dmg, %.1fs air", self.lastDmg, now - (self.takeoffAt or now)))
                self.dmgLog[9] = nil
            end
            hudDirty = true
            if s.autoOff then
                setEnabled(self, false)
            end
            return
        end
        if self.stage == "wait" then
            if self.kbAt then
                self.kbAt = nil
                self.stage = nil
                self.launched = true
                self.hpAtLaunch = self.hpAtAim
                self.takeoffAt = now
                self.bucket = 0
                self.lastX, self.lastZ = st.x, st.z
                if s.flat then
                    self.flatY = (self.startY or st.y) + clamp(s.height, 0, 3)
                    st.my = clamp(self.flatY - st.y, -0.4, 0.42)
                else
                    self.flatY = nil
                    st.my = max(st.my or 0, clamp(s.lift, 0, 3))
                end
                self.boostLeft = clamp(floor(s.ticks), 1, 90)
            elseif now - (self.stageAt or now) > 1.5 then
                self.stage = nil
                self.fails = (self.fails or 0) + 1
            end
            return
        end
        if self.stage == "aim" then
            local bd = s.noDmg and clamp(s.edgeDist or 1.85, 1.6, 1.95) or clamp(s.blastDist or 0, 0, 1.9)
            if bd > 0.05 then
                local r = rad((st.yaw or 0) + 180)
                local along = (st.mx or 0) * -math.sin(r) + (st.mz or 0) * math.cos(r)
                bd = clamp(bd + along * 7, 0.2, s.noDmg and 1.95 or 1.9)
            end
            Aim.request((st.yaw or 0) + 180, bd > 0.05 and deg(atan2(Physics.EYE, bd)) or clamp(s.pitch, 30, 90), 9)
            local p = Aim.pending
            if p and p.priority == 9 then
                p.fireballFly = true
            end
            local last = Aim.last
            if last and last.fireballFly then
                local slot = self.slot
                self.stage, self.stageAt = "wait", now
                local prev = Inv.sel
                task.spawn(function()
                    pcall(setthreadidentity, 2)
                    if Inv.sel ~= slot then
                        pcall(Inv.select, slot)
                    end
                    local ok, seq = pcall(Inv.act, "launch", slot)
                    if ok and seq then
                        pcall(Inv.predictTake, seq, slot, 1)
                    end
                    if prev and prev ~= slot then
                        pcall(Inv.select, prev)
                    end
                end)
            elseif now - (self.stageAt or now) > 0.6 then
                self.stage = nil
            end
            return
        end
        if not self.launched and st.onGround and hj then
            local slot = hj:fbSlot()
            if slot then
                self.stage, self.slot, self.stageAt = "aim", slot, now
                self.startY = st.y
                self.hpAtAim = LocalPlayer:GetAttribute("Health")
            end
        end
    end
end

do
    local Snow = register({
        name = "Snowflake",
        category = "Visual",
        key = nil,
        settings = {
            style = "Mixed",
            count = 90,
            speed = 1,
            size = 1,
            wind = 0.2,
            sway = 1,
            alpha = 0.15,
            parallax = true,
            area = "Screen",
            seasonal = true,
            endDay = 26,
            color = Color3.fromRGB(235, 245, 255),
        },
        tag = function(self)
            return self.settings.style
        end,
    })
    Snow.choices = { style = { "Mixed", "Flakes", "Dots" }, area = { "Screen", "Window" } }

    function Snow.inSeason(self)
        if not self.settings.seasonal then
            return true
        end
        local now = os.clock()
        if not self.seasonAt or now - self.seasonAt > 30 then
            self.seasonAt = now
            local ok, t = pcall(os.date, "*t")
            self.season = ok and self:seasonFor(t) or false
        end
        return self.season
    end

    function Snow.seasonFor(self, t)
        return type(t) == "table" and t.month == 12 and t.day <= clamp(floor(self.settings.endDay or 26), 1, 31)
    end

    function Snow.region(self)
        if self.settings.area == "Screen" then
            local view = camera.ViewportSize
            return view.X, view.Y, HUD.scale or 1
        end
        local win = hookState.menuWin
        if not win then
            return 640, 420, 1
        end
        return win.Size.X.Offset, win.Size.Y.Offset, 1
    end

    function Snow.clear(self)
        if self.gui then
            self.gui:Destroy()
        end
        self.shown = nil
        self.gui, self.flakes, self.builtKey, self.styleKey = nil, nil, nil, nil
        self.yaw, self.pitch, self.at = nil, nil, nil
    end

    function Snow.build(self)
        self:clear()
        local s = self.settings
        local g
        if s.area == "Screen" then
            g = Instance.new("ScreenGui")
            g.Name = "isreal_snow"
            g.ResetOnSpawn = false
            g.IgnoreGuiInset = true
            g.DisplayOrder = 999
            g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
            g.Enabled = false
            g.Parent = gui.Parent
        else
            local win = hookState.menuWin
            if not win then
                return
            end
            g = Instance.new("Frame")
            g.Name = "isreal_snow"
            g.BackgroundTransparency = 1
            g.BorderSizePixel = 0
            g.Size = UDim2.fromScale(1, 1)
            g.ClipsDescendants = true
            g.ZIndex = 40
            g.Visible = false
            g.Parent = win
        end
        self.gui = g
        local vw, vh = self:region()
        local view = Vector2.new(vw, vh)
        local n = clamp(floor(s.count), 10, 300)
        local flakes = {}
        for i = 1, n do
            local dot = s.style == "Dots" or (s.style == "Mixed" and math.random() < 0.6)
            local el
            if dot then
                el = Instance.new("Frame")
                el.BorderSizePixel = 0
                local c = Instance.new("UICorner")
                c.CornerRadius = UDim.new(1, 0)
                c.Parent = el
            else
                el = Instance.new("Frame")
                el.BackgroundTransparency = 1
                el.BorderSizePixel = 0
                for k = 0, 5 do
                    local bar = Instance.new("Frame")
                    bar.Name = k < 3 and "arm" or "twig"
                    bar.BorderSizePixel = 0
                    bar.AnchorPoint = Vector2.new(0.5, 0.5)
                    bar.Position = UDim2.fromScale(0.5, 0.5)
                    bar.Rotation = k < 3 and k * 60 or (k - 3) * 60 + 30
                    bar.ZIndex = 40
                    bar.Parent = el
                end
                local core = Instance.new("Frame")
                core.Name = "core"
                core.BorderSizePixel = 0
                core.AnchorPoint = Vector2.new(0.5, 0.5)
                core.Position = UDim2.fromScale(0.5, 0.5)
                core.ZIndex = 41
                core.Parent = el
                local cc = Instance.new("UICorner")
                cc.CornerRadius = UDim.new(1, 0)
                cc.Parent = core
            end
            el.AnchorPoint = Vector2.new(0.5, 0.5)
            el.ZIndex = 40
            el.Active = false
            el.Parent = g
            flakes[i] = {
                el = el,
                dot = dot,
                depth = 0.35 + math.random() * 0.65,
                x = math.random() * view.X,
                y = math.random() * view.Y,
                phase = math.random() * math.pi * 2,
                rot = math.random() * 360,
                spin = (math.random() - 0.5) * 90,
            }
        end
        self.flakes = flakes
        self.builtKey = s.style .. n .. tostring(s.area)
    end

    function Snow.show(self, on)
        if self.shown == on or not self.gui then
            return
        end
        self.shown = on
        if self.gui:IsA("ScreenGui") then
            self.gui.Enabled = on
        else
            self.gui.Visible = on
        end
        self.at, self.yaw, self.pitch = nil, nil, nil
    end

    function Snow.restyle(self, sc)
        local s = self.settings
        local size = clamp(s.size, 0.4, 3)
        local alpha = clamp(s.alpha, 0, 0.9)
        local col = typeof(s.color) == "Color3" and s.color or Color3.new(1, 1, 1)
        for _, f in ipairs(self.flakes) do
            local d = f.depth
            local t = clamp(alpha + (1 - d) * 0.45, 0, 0.97)
            if f.dot then
                local px = max(2, floor((2 + 3 * d) * size * sc + 0.5))
                f.el.Size = UDim2.fromOffset(px, px)
                f.el.BackgroundColor3 = col
                f.el.BackgroundTransparency = t
            else
                local px = max(6, floor((8 + 10 * d) * size * sc + 0.5))
                local thick = max(1, floor(px / 9 + 0.5))
                f.el.Size = UDim2.fromOffset(px, px)
                for _, c in ipairs(f.el:GetChildren()) do
                    if c.Name == "arm" then
                        c.Size = UDim2.fromOffset(px, thick)
                    elseif c.Name == "twig" then
                        c.Size = UDim2.fromOffset(floor(px * 0.5 + 0.5), thick)
                    elseif c.Name == "core" then
                        c.Size = UDim2.fromOffset(thick * 3, thick * 3)
                    end
                    c.BackgroundColor3 = col
                    c.BackgroundTransparency = t
                end
            end
        end
    end

    function Snow.onRender(self)
        local s = self.settings
        if not self.gui or not self.gui.Parent or self.builtKey ~= s.style .. clamp(floor(s.count), 10, 300) .. tostring(s.area) then
            self:build()
            if not self.gui then
                return
            end
        end
        local open = hookState.menuIsOpen and hookState.menuIsOpen() and self:inSeason() or false
        self:show(open)
        if not open then
            return
        end
        local W, H, sc = self:region()
        local key = string.format("%.2f|%.2f|%s|%.2f", s.size, s.alpha, typeof(s.color) == "Color3" and s.color:ToHex() or "", sc)
        if key ~= self.styleKey then
            self.styleKey = key
            self:restyle(sc)
        end
        local now = os.clock()
        local dt = clamp(now - (self.at or now), 0, 0.1)
        self.at = now
        local look = camera.CFrame.LookVector
        local yaw = math.atan2(-look.X, -look.Z)
        local pitch = math.asin(clamp(look.Y, -1, 1))
        local dyaw, dpitch = 0, 0
        if s.parallax and s.area == "Screen" and self.yaw then
            dyaw = (yaw - self.yaw + math.pi) % (2 * math.pi) - math.pi
            dpitch = pitch - self.pitch
        end
        self.yaw, self.pitch = yaw, pitch
        local pxPerRad = H / math.rad(clamp(camera.FieldOfView, 1, 120))
        local fall = clamp(s.speed, 0.2, 4) * sc * dt
        local wind = clamp(s.wind, -2, 2) * 60 * sc * dt
        local sway = clamp(s.sway, 0, 3) * 18 * sc * dt
        for _, f in ipairs(self.flakes) do
            local d = f.depth
            f.phase = f.phase + dt * (0.8 + d)
            f.x = f.x + wind * d + math.sin(f.phase) * sway * d + dyaw * pxPerRad * d
            f.y = f.y + (40 + 70 * d) * fall + dpitch * pxPerRad * d
            if f.y > H + 24 then
                f.y = -24 - math.random() * 40
                f.x = math.random() * W
            elseif f.y < -90 then
                f.y = H + 20
                f.x = math.random() * W
            end
            if f.x < -30 then
                f.x = f.x + W + 60
            elseif f.x > W + 30 then
                f.x = f.x - W - 60
            end
            f.el.Position = UDim2.fromOffset(f.x, f.y)
            if not f.dot then
                f.rot = f.rot + f.spin * dt
                f.el.Rotation = f.rot
            end
        end
    end

    function Snow.onDisable(self)
        self:clear()
    end
end

do
    local Preview = register({
        name = "ESPPreview",
        category = "Visual",
        key = nil,
        settings = {
            spin = 35,
            width = 230,
            ox = 455,
            oy = 0,
        },
        tag = function(self)
            return nil
        end,
    })

    local function frame(parent, props)
        local f = Instance.new("Frame")
        f.BorderSizePixel = 0
        for k, v in pairs(props) do
            f[k] = v
        end
        f.Parent = parent
        return f
    end

    local function label(parent, size, color, align)
        local l = Instance.new("TextLabel")
        l.BackgroundTransparency = 1
        l.Font = Enum.Font.ArialBold
        l.TextSize = size
        l.TextColor3 = color
        l.TextXAlignment = align or Enum.TextXAlignment.Left
        l.RichText = true
        l.ZIndex = 62
        l.Parent = parent
        return l
    end

    function Preview.dropMirror(self)
        if self.mirror then
            pcall(self.mirror.destroy, self.mirror)
        end
        self.mirror, self.mirrorKey, self.mirrorModel = nil, nil, nil
    end

    function Preview.clear(self)
        self:dropMirror()
        for _, c in ipairs(self.conns or {}) do
            c:Disconnect()
        end
        self.conns = nil
        if self.root then
            self.root:Destroy()
        end
        self.root, self.ui, self.shown, self.builtFor, self.dragging = nil, nil, nil, nil, nil
    end

    function Preview.build(self)
        self:clear()
        local win = hookState.menuWin
        local host = win and win.Parent
        if not host then
            return
        end
        local col = hookState.menuCol or {}
        local W = clamp(floor(self.settings.width or 230), 180, 320)
        local H = win.Size.Y.Offset
        local root = frame(host, {
            Name = "isreal_espPreview",
            AnchorPoint = Vector2.new(0.5, 0.5),
            Size = UDim2.fromOffset(W, H),
            BackgroundColor3 = col.bg or Color3.fromRGB(12, 10, 10),
            BackgroundTransparency = 0.08,
            ZIndex = 60,
            Visible = false,
        })
        local rc = Instance.new("UICorner")
        rc.CornerRadius = UDim.new(0, 10)
        rc.Parent = root
        local rs = Instance.new("UIStroke")
        rs.Color = col.stroke or Color3.fromRGB(70, 8, 8)
        rs.Thickness = 1
        rs.Parent = root
        local head = frame(root, { Name = "head", Size = UDim2.new(1, 0, 0, 36), BackgroundTransparency = 1, ZIndex = 61, Active = true })
        local title = label(head, 15, col.text or Color3.fromRGB(215, 215, 215))
        title.Position = UDim2.fromOffset(14, 0)
        title.Size = UDim2.new(1, -28, 1, 0)
        title.Text = "ESP Preview"
        frame(root, {
            Size = UDim2.new(1, -28, 0, 1),
            Position = UDim2.fromOffset(14, 36),
            BackgroundColor3 = col.stroke or Color3.fromRGB(70, 8, 8),
            ZIndex = 61,
        })
        local VW, VH = W - 20, H - 54
        local vp = Instance.new("ViewportFrame")
        vp.Position = UDim2.fromOffset(10, 44)
        vp.Size = UDim2.fromOffset(VW, VH)
        vp.BackgroundColor3 = col.panel or Color3.fromRGB(18, 13, 13)
        vp.BorderSizePixel = 0
        vp.Ambient = Color3.fromRGB(200, 200, 200)
        vp.LightColor = Color3.fromRGB(255, 255, 255)
        vp.LightDirection = Vector3.new(-1, -1, -1)
        vp.ZIndex = 61
        vp.Parent = root
        local vc = Instance.new("UICorner")
        vc.CornerRadius = UDim.new(0, 8)
        vc.Parent = vp
        local cam = Instance.new("Camera")
        cam.FieldOfView = 40
        cam.Parent = vp
        vp.CurrentCamera = cam
        local ov = frame(root, {
            Name = "overlay",
            Position = vp.Position,
            Size = vp.Size,
            BackgroundTransparency = 1,
            ClipsDescendants = true,
            ZIndex = 62,
        })
        local function stroked(z)
            local f = frame(ov, { BackgroundTransparency = 1, ZIndex = z })
            local s = Instance.new("UIStroke")
            s.Thickness = 1.5
            s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
            s.Parent = f
            return f, s
        end
        local glow = {}
        for i = 1, 3 do
            local f, s = stroked(62)
            local c = Instance.new("UICorner")
            c.CornerRadius = UDim.new(0, 4 + i * 3)
            c.Parent = f
            s.Thickness = 2 + i
            glow[i] = { f = f, s = s }
        end
        local pBox, pBoxS = stroked(64)
        local wBox, wBoxS = stroked(65)
        wBox.BackgroundTransparency = 0.85
        local hpBg = frame(ov, { BackgroundColor3 = Color3.fromRGB(10, 10, 10), BackgroundTransparency = 0.3, ZIndex = 64 })
        local hpFill = frame(hpBg, { BackgroundColor3 = Color3.fromRGB(85, 230, 85), AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), ZIndex = 65 })
        local tracer = frame(ov, { AnchorPoint = Vector2.new(0.5, 0.5), ZIndex = 63 })
        local pName = label(ov, 13, Color3.new(1, 1, 1), Enum.TextXAlignment.Center)
        pName.ZIndex = 66
        local wName = label(ov, 13, Color3.new(1, 1, 1), Enum.TextXAlignment.Center)
        wName.ZIndex = 66
        if self.GameUI == nil then
            local ok, mod = pcall(require, ClientFolder:FindFirstChild("UI"))
            self.GameUI = ok and type(mod) == "table" and mod or false
        end
        local function gameTag()
            local bg = frame(ov, {
                AnchorPoint = Vector2.new(0.5, 0.5),
                BackgroundColor3 = Color3.new(0, 0, 0),
                BackgroundTransparency = 0.75,
                ZIndex = 66,
                Visible = false,
            })
            local t = { bg = bg, holder = Instance.new("Frame") }
            local GameUI = self.GameUI
            if GameUI then
                task.spawn(function()
                    local ok, lbl = pcall(GameUI.text, t.holder, "", { Shadow = false })
                    if ok and typeof(lbl) == "Instance" then
                        t.label, t.outer = lbl, lbl.Parent
                    end
                end)
            end
            return t
        end
        local tagName, tagHp = gameTag(), gameTag()
        self.root = root
        self.ui = {
            vp = vp, cam = cam, ov = ov, VW = VW, VH = VH,
            glow = glow, pBox = pBox, pBoxS = pBoxS, wBox = wBox, wBoxS = wBoxS,
            hpBg = hpBg, hpFill = hpFill, tracer = tracer, pName = pName, wName = wName,
            tagName = tagName, tagHp = tagHp,
        }
        self.builtFor = win
        self.builtW = W
        self.rot = self.rot or 0
        local drag
        self.conns = {
            head.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 then
                    drag = { mouse = input.Position, ox = self.settings.ox or 455, oy = self.settings.oy or 0 }
                    self.dragging = true
                end
            end),
            UserInputService.InputChanged:Connect(function(input)
                if drag and input.UserInputType == Enum.UserInputType.MouseMovement then
                    local sc = hookState.menuScale and hookState.menuScale.Scale or 1
                    local d = (input.Position - drag.mouse) / (sc > 0 and sc or 1)
                    self.settings.ox = floor(drag.ox + d.X + 0.5)
                    self.settings.oy = floor(drag.oy + d.Y + 0.5)
                end
            end),
            UserInputService.InputEnded:Connect(function(input)
                if drag and input.UserInputType == Enum.UserInputType.MouseButton1 then
                    drag = nil
                    self.dragging = nil
                    configChanged()
                end
            end),
        }
    end

    function Preview.project(self, world)
        local u = self.ui
        local p = u.cam.CFrame:PointToObjectSpace(world)
        local depth = -p.Z
        if depth <= 0.05 then
            return nil
        end
        local t = math.tan(math.rad(u.cam.FieldOfView) / 2)
        return (p.X / (depth * t * (u.VW / u.VH)) + 1) / 2 * u.VW, (1 - p.Y / (depth * t)) / 2 * u.VH
    end

    local function colourOf(s, key)
        local c = s and s[key]
        return typeof(c) == "Color3" and c or Color3.new(1, 1, 1)
    end

    function Preview.syncModel(self, tint)
        local model = workspace:FindFirstChild("LocalBody")
        local MirrorClass = hookState.Mirror
        if not model or not MirrorClass then
            self:dropMirror()
            return nil
        end
        local key = tint and tint:ToHex() or "skin"
        if self.mirror and (self.mirrorModel ~= model or self.mirrorKey ~= key) then
            self:dropMirror()
        end
        if not self.mirror then
            self:classify(model)
            self.mirror = MirrorClass.new(model, self.ui.vp, nil, {
                noTextures = tint ~= nil,
                tint = tint,
                keep = function(part)
                    if not self.known[part] then
                        self:classify(model)
                    end
                    return not self.torso or self.roles[part] ~= nil
                end,
            })
            self.mirrorModel, self.mirrorKey = model, key
        end
        self.mirror:sync()
        return model
    end

    function Preview.classify(self, model)
        local known, roles, boxes, flats, torso = {}, {}, {}, {}, nil
        for _, d in ipairs(model:GetDescendants()) do
            if d:IsA("BasePart") then
                known[d] = true
                local s = d.Size
                if min(s.X, s.Y, s.Z) < 0.05 then
                    flats[#flats + 1] = d
                else
                    boxes[#boxes + 1] = d
                    if not torso and math.abs(s.X - 2 * s.Z) < 0.05 and math.abs(s.Y - 3 * s.Z) < 0.05 then
                        torso = d
                    end
                end
            end
        end
        self.known, self.roles, self.torso = known, roles, torso
        if not torso then
            return
        end
        local px = torso.Size.X / 8
        local tol = px * 0.15
        local function shape(s, a, b, c)
            return math.abs(s.X - a * px) <= tol and math.abs(s.Y - b * px) <= tol and math.abs(s.Z - c * px) <= tol
        end
        local body = {}
        for _, d in ipairs(boxes) do
            local s = d.Size
            local kind = d == torso and "torso"
                or shape(s, 8, 8, 8) and "head"
                or (shape(s, 4, 12, 4) or shape(s, 3, 12, 4)) and "limb"
                or nil
            if kind then
                roles[d] = { kind = kind }
                body[#body + 1] = d
            end
        end
        local ftol = px * 0.35
        local function onFace(b, d)
            local rel = b.CFrame:ToObjectSpace(d.CFrame)
            local s = d.Size
            local function ext(v)
                return math.abs(v.X) * s.X + math.abs(v.Y) * s.Y + math.abs(v.Z) * s.Z
            end
            local rx, ry, rz = rel.RightVector, rel.UpVector, -rel.LookVector
            local e = { ext(Vector3.new(rx.X, ry.X, rz.X)), ext(Vector3.new(rx.Y, ry.Y, rz.Y)), ext(Vector3.new(rx.Z, ry.Z, rz.Z)) }
            local p = { rel.Position.X, rel.Position.Y, rel.Position.Z }
            local bs = { b.Size.X, b.Size.Y, b.Size.Z }
            local thin
            for i = 1, 3 do
                if e[i] < 0.05 then
                    if thin then
                        return false
                    end
                    thin = i
                end
            end
            if not thin then
                return false
            end
            for i = 1, 3 do
                if i == thin then
                    if math.abs(math.abs(p[i]) - (bs[i] / 2 + px / 2)) > ftol then
                        return false
                    end
                elseif math.abs(e[i] - (bs[i] + px)) > ftol or math.abs(p[i]) > ftol then
                    return false
                end
            end
            return true
        end
        for _, d in ipairs(flats) do
            for _, b in ipairs(body) do
                if onFace(b, d) then
                    roles[d] = { kind = "flat", owner = b }
                    break
                end
            end
        end
    end

    function Preview.pose(self)
        local m, torso, roles = self.mirror, self.torso, self.roles
        if not (m and m.src and torso and torso.Parent and roles) then
            return nil
        end
        local T = torso.CFrame
        local lv = T.LookVector
        local T0 = CFrame.new(T.Position) * CFrame.Angles(0, atan2(-lv.X, -lv.Z), 0)
        local ts = torso.Size
        local placed = self.placed or {}
        self.placed = placed
        table.clear(placed)
        local parts, frames = self.poseParts or {}, self.poseFrames or {}
        self.poseParts, self.poseFrames = parts, frames
        local src, dst, n = m.src, m.dst, 0
        for pass = 1, 2 do
            for i = 1, #src do
                local a = src[i]
                local r = roles[a]
                local cf
                if r and pass == 1 then
                    if r.kind == "torso" then
                        cf = T0
                    elseif r.kind == "head" then
                        cf = T0 * CFrame.new(0, (ts.Y + a.Size.Y) / 2, 0)
                    elseif r.kind == "limb" then
                        local lp = T:PointToObjectSpace(a.Position)
                        local side = lp.X < 0 and -1 or 1
                        if math.abs(lp.X) > ts.X * 0.4 then
                            cf = T0 * CFrame.new(side * (ts.X + a.Size.X) / 2, (ts.Y - a.Size.Y) / 2, 0)
                        else
                            cf = T0 * CFrame.new(side * a.Size.X / 2, -(ts.Y + a.Size.Y) / 2, 0)
                        end
                    end
                    placed[a] = cf
                elseif r and pass == 2 and r.kind == "flat" then
                    local o = placed[r.owner]
                    if o then
                        cf = o * r.owner.CFrame:ToObjectSpace(a.CFrame)
                    end
                end
                if cf then
                    n = n + 1
                    parts[n], frames[n] = dst[i], cf
                end
            end
        end
        for i = #parts, n + 1, -1 do
            parts[i], frames[i] = nil, nil
        end
        if n > 0 and not pcall(workspace.BulkMoveTo, workspace, parts, frames, Enum.BulkMoveMode.FireCFrameChanged) then
            for i = 1, n do
                parts[i].CFrame = frames[i]
            end
        end
        return T0, T.Position.Y - ts.Y
    end

    function Preview.tagLines(self, hp)
        local name = LocalPlayer.Name
        local now = os.clock()
        if not self.topAt or now - self.topAt > 1 then
            self.topAt = now
            task.spawn(function()
                local ok, top = pcall(function()
                    local Ranks = require(Shared:FindFirstChild("Ranks"))
                    local rank = LocalPlayer:GetAttribute("Rank")
                    local team = Teams and Teams.LIST and Teams.LIST[LocalPlayer:GetAttribute("Team") or 0]
                    if team then
                        return "§" .. team.code .. "§l" .. team.letter .. " " .. (Ranks.prefix(rank) or "") .. "§" .. team.code .. name
                    elseif rank then
                        return Ranks.name(rank, name)
                    end
                    return "§f" .. name
                end)
                self.topLine = ok and type(top) == "string" and top or "§f" .. name
            end)
        end
        return self.topLine or "§f" .. name, "§f" .. math.ceil(hp) .. " §c\u{2764}"
    end

    function Preview.setTag(self, t, str, k, x, y)
        if not t.label then
            return false
        end
        local outer = t.outer
        if t.str ~= str or t.k ~= k then
            outer.TextSize = 8 * k
            outer.Size = UDim2.fromOffset(outer.Size.X.Offset, 8 * k)
            if t.label.Text == str then
                t.label.Text = ""
            end
            t.label.Text = str
            t.str, t.k = str, k
            t.wait = 2
        end
        if t.wait then
            t.wait = t.wait - 1
            if t.wait <= 0 then
                t.wait = nil
                if t.copy then
                    t.copy:Destroy()
                end
                local c = outer:Clone()
                c.AnchorPoint = Vector2.new(0.5, 0.5)
                c.Position = UDim2.fromScale(0.5, 0.5)
                c.ZIndex = 67
                c.Parent = t.bg
                t.copy = c
                t.w0 = outer.Size.X.Offset / k
            end
        end
        if not t.copy then
            return false
        end
        t.bg.Size = UDim2.fromOffset(t.copy.Size.X.Offset + 2 * k, 10 * k)
        t.bg.Position = UDim2.fromOffset(x, y)
        return true
    end

    function Preview.draw(self, dt)
        local u = self.ui
        local pe, we, ch, gl = Modules.PlayerESP, Modules.WallESP, Modules.Chams, Modules.GlowESP
        local pOn = pe and pe.enabled
        local wOn = we and we.enabled
        local gOn = gl and gl.enabled
        local ps = pOn and pe.settings or {}
        local ws = wOn and we.settings or {}
        local tint
        if ch and ch.enabled then
            tint = colourOf(ch.settings, "enemy")
        elseif wOn and not ws.skin then
            tint = colourOf(ws, "enemy")
        end
        local model = self:syncModel(tint)
        if not model then
            return
        end
        local hw = (Physics.HALF_W or 0.3) * BLOCK
        local hh = (Physics.HEIGHT or 1.8) * BLOCK
        local T0, feetY = self:pose()
        local bx0, look
        if T0 then
            bx0, look = T0.Position, T0.LookVector
        else
            local ok, cf, size = pcall(model.GetBoundingBox, model)
            if not ok then
                return
            end
            feetY = cf.Position.Y - size.Y / 2
            local root = model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart")
            bx0 = root and root.Position or cf.Position
            look = (root and root.CFrame.LookVector) or Vector3.new(0, 0, -1)
        end
        local center = Vector3.new(bx0.X, feetY + hh / 2, bx0.Z)
        self.rot = (self.rot + math.rad(clamp(self.settings.spin or 35, 0, 180)) * dt) % (math.pi * 2)
        local face = math.atan2(look.X, look.Z) + self.rot
        local dist = hh * 2.15
        u.cam.CFrame = CFrame.lookAt(center + Vector3.new(math.sin(face) * dist, hh * 0.12, math.cos(face) * dist), center)
        local x0, y0, x1, y1 = huge, huge, -huge, -huge
        for _, cx in ipairs({ -hw, hw }) do
            for _, cy in ipairs({ 0, hh }) do
                for _, cz in ipairs({ -hw, hw }) do
                    local sx, sy = self:project(Vector3.new(center.X + cx, feetY + cy, center.Z + cz))
                    if sx then
                        x0, y0, x1, y1 = min(x0, sx), min(y0, sy), max(x1, sx), max(y1, sy)
                    end
                end
            end
        end
        if x0 == huge then
            return
        end
        local bx, by, bw, bh = x0, y0, x1 - x0, y1 - y0
        local hp = LocalPlayer:GetAttribute("Health") or MAX_HEALTH
        local who = LocalPlayer.Name

        local tagsOn = wOn and ws.wallTags ~= false and u.tagName.label ~= nil
        local nameTop = by
        u.tagName.bg.Visible = tagsOn
        u.tagHp.bg.Visible = tagsOn
        if tagsOn then
            local top, bottom = self:tagLines(hp)
            local hpAt = Vector3.new(center.X, feetY + (1.8 + 0.5 - 0.0933333408) * BLOCK, center.Z)
            local nameAt = hpAt + Vector3.new(0, 0.27600002208 * BLOCK, 0)
            local hx, hy = self:project(hpAt)
            local nx, ny = self:project(nameAt)
            if hx and nx then
                local depth = -u.cam.CFrame:PointToObjectSpace(nameAt).Z
                local kTrue = 0.08 * u.VH / (2 * depth * math.tan(math.rad(u.cam.FieldOfView) / 2))
                local widest = max(u.tagName.w0 or #who * 6, u.tagHp.w0 or 24)
                local k = clamp(floor(min(kTrue, (u.VW - 12) / (widest + 2)) * 4) / 4, 1, 6)
                u.tagHp.bg.Visible = self:setTag(u.tagHp, bottom, k, hx, hy)
                u.tagName.bg.Visible = self:setTag(u.tagName, top, k, nx, ny)
                if u.tagName.bg.Visible then
                    nameTop = ny - 5 * k
                end
            else
                u.tagName.bg.Visible = false
                u.tagHp.bg.Visible = false
            end
        end

        u.pBox.Visible = pOn and ps.box ~= false
        if u.pBox.Visible then
            u.pBox.Position = UDim2.fromOffset(bx, by)
            u.pBox.Size = UDim2.fromOffset(bw, bh)
            u.pBoxS.Color = colourOf(ps, "enemy")
        end
        u.hpBg.Visible = pOn and ps.health ~= false
        if u.hpBg.Visible then
            u.hpBg.Position = UDim2.fromOffset(bx - 6, by)
            u.hpBg.Size = UDim2.fromOffset(3, bh)
            u.hpFill.Size = UDim2.fromScale(1, clamp(hp / MAX_HEALTH, 0, 1))
        end
        u.pName.Visible = pOn and ps.name ~= false
        if u.pName.Visible then
            u.pName.Text = who
            u.pName.TextColor3 = colourOf(ps, "enemy")
            u.pName.Position = UDim2.fromOffset(bx - 30, min(by, nameTop) - 18)
            u.pName.Size = UDim2.fromOffset(bw + 60, 14)
        end
        u.tracer.Visible = pOn and ps.tracer == true
        if u.tracer.Visible then
            local ax, ay = u.VW / 2, u.VH
            local tx, ty = bx + bw / 2, by + bh
            u.tracer.Position = UDim2.fromOffset((ax + tx) / 2, (ay + ty) / 2)
            u.tracer.Size = UDim2.fromOffset(sqrt((tx - ax) ^ 2 + (ty - ay) ^ 2), 1)
            u.tracer.Rotation = deg(atan2(ty - ay, tx - ax))
            u.tracer.BackgroundColor3 = colourOf(ps, "enemy")
        end

        u.wBox.Visible = wOn and ws.box ~= false
        if u.wBox.Visible then
            local c = colourOf(ws, "enemy")
            u.wBox.Position = UDim2.fromOffset(bx - 2, by - 2)
            u.wBox.Size = UDim2.fromOffset(bw + 4, bh + 4)
            u.wBox.BackgroundColor3 = c
            u.wBoxS.Color = c
        end
        u.wName.Visible = wOn and ws.label == true
        if u.wName.Visible then
            local c = colourOf(ws, "enemy")
            u.wName.Text = string.format('<font color="#%s">%s</font> <font color="#55ff55">%.1f</font><font color="#ff4040">\u{2665}</font>', c:ToHex(), who, hp / 2)
            u.wName.Position = UDim2.fromOffset(bx - 30, min(by, nameTop) - (u.pName.Visible and 34 or 18))
            u.wName.Size = UDim2.fromOffset(bw + 60, 14)
        end

        local gc = gOn and colourOf(gl.settings, "color") or nil
        local gOp = gOn and clamp(gl.settings.opacity or 0.85, 0, 1) or 0
        for i, g in ipairs(u.glow) do
            g.f.Visible = gOn and true or false
            if gOn then
                local pad = i * 3
                g.f.Position = UDim2.fromOffset(bx - pad, by - pad)
                g.f.Size = UDim2.fromOffset(bw + pad * 2, bh + pad * 2)
                g.s.Color = gc
                g.s.Transparency = clamp(1 - gOp * (0.75 - i * 0.2), 0, 1)
            end
        end
    end

    function Preview.onRender(self)
        local win = hookState.menuWin
        local menu = hookState.menu
        local open = menu and menu.open and win ~= nil
        if open and (not self.root or not self.root.Parent or self.builtFor ~= win
            or self.builtW ~= clamp(floor(self.settings.width or 230), 180, 320)) then
            self:build()
        end
        if not self.root then
            return
        end
        if self.shown ~= open then
            self.shown = open
            self.root.Visible = open
            self.at = nil
            if not open then
                self:dropMirror()
            end
        end
        if not open then
            return
        end
        self.root.Position = UDim2.new(0.5, self.settings.ox or 455, 0.5, self.settings.oy or 0)
        local now = os.clock()
        local dt = clamp(now - (self.at or now), 0, 0.1)
        self.at = now
        self:draw(dt)
    end

    function Preview.onDisable(self)
        self:clear()
    end
end

Controller.beforeTick(function()
    if not alive or getgenv().ISREAL_TOKEN ~= guard then
        return
    end
    Aim.pending = nil
    eachEnabled("onTick")
    local th = hookState.tickHook
    if th then
        local ok, e = pcall(th)
        if not ok then
            hookState.tickHook = nil
            warn("[Brutality] tickHook: " .. tostring(e))
        end
    end
    if not Scaffold.enabled then
        pcall(Scaffold.buyTick, Scaffold)
    end
    local rbm = hookState.remoteBuyMod
    if rbm and not rbm.enabled and (#rbm.queue > 0 or rbm.offX ~= 0 or rbm.offZ ~= 0) then
        pcall(rbm.onTick, rbm)
    end
end)

local lastViewport = Vector2.zero

local frameConn = RunService.RenderStepped:Connect(function()
    if not alive or getgenv().ISREAL_TOKEN ~= guard then
        return
    end
    camera = workspace.CurrentCamera
    local vp = camera.ViewportSize
    if vp ~= lastViewport then
        lastViewport = vp
        hudDirty = true
    end
    pcall(hookState.lobbyHoldFn)
    eachEnabled("onRender")
    if hookState.gameWindowOpen() then
        for _, p in pairs(pools) do
            for _, it in ipairs(p.items) do
                it.Visible = false
            end
        end
    end
    if hudDirty then
        hudDirty = false
        refreshArraylist()
    end
end)

local hudConn = RunService.RenderStepped:Connect(function(dt)
    if not alive or not HUD.visible then
        return
    end
    local list = HUD.list
    if #list == 0 then
        return
    end
    local rowH = unit("rowHeight")
    local off = max(1, unit("shadow"))
    local left = HUD.side == "left"
    local k = 1 - math.exp(-dt * 14)
    local t = os.clock() * 6
    local y, gone = 0, false
    local ifs = Modules.Interface and Modules.Interface.settings or {}
    local textShadow = ifs.textShadow ~= false
    local bgAlpha = clamp(ifs.bgAlpha or 0.55, 0, 1)
    local bgShift = left and UDim2.fromOffset(-3, 0) or UDim2.fromOffset(3, 0)
    for i, entry in ipairs(list) do
        local st, row = entry.st, entry.row
        local target = entry.mod.enabled and 1 or 0
        st.a = st.a + (target - st.a) * k
        if math.abs(target - st.a) < 0.01 then
            st.a = target
        end
        if st.a <= 0 and target == 0 then
            gone = true
        end
        st.y = st.y and (st.y + (y - st.y) * k) or y
        local slide = (1 - st.a) * (entry.width + 12)
        local pos = left and UDim2.new(0, -slide, 0, st.y) or UDim2.new(1, slide, 0, st.y)
        row.label.Position = pos
        row.shadow.Position = pos + UDim2.fromOffset(off, off)
        row.label.TextTransparency = 1 - st.a
        row.shadow.TextTransparency = textShadow and (1 - st.a * 0.85) or 1
        row.bg.Position = pos + bgShift
        row.bg.BackgroundTransparency = 1 - st.a * (1 - bgAlpha)
        row.strip.BackgroundTransparency = 1 - st.a
        row.strip.BackgroundColor3 = Theme.red
        local w = math.sin((i - 1) * 0.42 - t) * 0.5 + 0.5
        row.label.TextColor3 = Theme.red:Lerp(Theme.dark, w * w * (3 - 2 * w))
        y = y + rowH * st.a
    end
    if gone then
        hudDirty = true
    end
end)

---------------------------------------------------------------------------
-- config
---------------------------------------------------------------------------

local HttpService = game:GetService("HttpService")
local CONFIG_PATH = "isreal/config.json"
local MENU_KEY = Enum.KeyCode.RightShift
local RESERVED = {
    [Enum.KeyCode.RightShift] = true,
    [Enum.KeyCode.Insert] = true,
    [Enum.KeyCode.End] = true,
    [Enum.KeyCode.Escape] = true,
}

local function rebuildKeyMap()
    table.clear(KeyMap)
    for _, mod in ipairs(ModuleOrder) do
        if mod.key then
            KeyMap[mod.key] = mod
        end
    end
end

local function saveConfig(path)
    if not writefile then
        return
    end
    local data = { version = 1, modules = {} }
    for _, mod in ipairs(ModuleOrder) do
        local settings = {}
        for k, v in pairs(mod.settings or {}) do
            local t = type(v)
            if t == "number" or t == "boolean" or t == "string" then
                settings[k] = v
            elseif typeof(v) == "Color3" then
                settings[k] = "#" .. v:ToHex()
            end
        end
        data.modules[mod.name] = {
            enabled = mod.enabled or mod.lobbyHeld == true,
            key = mod.key and mod.key.Name or "none",
            settings = settings,
        }
    end
    writefile(path or CONFIG_PATH, HttpService:JSONEncode(data))
end

local saveQueued = false
configChanged = function()
    if saveQueued or not alive then
        return
    end
    saveQueued = true
    task.delay(1, function()
        saveQueued = false
        local ok, err = pcall(saveConfig)
        if not ok then
            warn("[Brutality] config save failed: " .. tostring(err))
        end
    end)
end

local function loadConfig(path, full)
    path = path or CONFIG_PATH
    if not (isfile and readfile and isfile(path)) then
        return false
    end
    local ok, data = pcall(function()
        return HttpService:JSONDecode(readfile(path))
    end)
    if not ok or type(data) ~= "table" or type(data.modules) ~= "table" then
        warn("[Brutality] config unreadable, using defaults")
        return false
    end
    if data.modules.RedPack and not data.modules.TexturePack then
        data.modules.TexturePack = data.modules.RedPack
    end
    for _, mod in ipairs(ModuleOrder) do
        local entry = data.modules[mod.name]
        if type(entry) == "table" then
            if type(entry.settings) == "table" and mod.settings then
                for k, v in pairs(entry.settings) do
                    if typeof(mod.settings[k]) == "Color3" then
                        if type(v) == "string" then
                            local okC, c = pcall(Color3.fromHex, v)
                            if okC then
                                mod.settings[k] = c
                            end
                        end
                    elseif mod.settings[k] ~= nil and type(mod.settings[k]) == type(v) then
                        mod.settings[k] = v
                    end
                end
            end
            if entry.key == "none" then
                mod.key = nil
            elseif type(entry.key) == "string" then
                local okKey, code = pcall(function()
                    return Enum.KeyCode[entry.key]
                end)
                if okKey and code then
                    mod.key = code
                end
            end
        end
    end
    rebuildKeyMap()
    local ui = Modules.Interface
    if full and ui and ui.settings.theme ~= "Custom" then
        ui.settings.themeApplied = ""
    end
    for _, mod in ipairs(ModuleOrder) do
        local entry = data.modules[mod.name]
        if type(entry) == "table" and entry.enabled == true then
            setEnabled(mod, true)
        elseif full and mod.enabled then
            setEnabled(mod, false)
        end
    end
    return true
end

---------------------------------------------------------------------------
-- menu
---------------------------------------------------------------------------

local SPEC = {
    ["PlayerESP.range"] = { 20, 400, 10 },
    ["BedESP.radius"] = { 20, 200, 5 },
    ["BedESP.yBand"] = { 4, 40, 1 },
    ["BedESP.cellsPerFrame"] = { 500, 8000, 500 },
    ["BedESP.rescanSeconds"] = { 1, 15, 1 },
    ["Chams.fill"] = { 0, 1, 0.05 },
    ["Chams.outline"] = { 0, 1, 0.05 },
    ["Chams.range"] = { 20, 400, 10 },
    ["KillAura.reach"] = { 3, 4.5, 0.1 },
    ["KillAura.viewHold"] = { 0, 3, 0.1 },
    ["KillAura.swingSpeed"] = { 1, 3, 1 },
    ["KillAura.delayTicks"] = { 1, 10, 1 },
    ["KillAura.resistTicks"] = { 0, 20, 1 },
    ["Fly.landDrop"] = { 4, 120, 1 },
    ["Fly.landWait"] = { 1, 20, 0.5 },
    ["Fly.landStep"] = { 0.1, 1, 0.05 },
    ["Fly.landRelease"] = { 0, 11, 0.5 },
    ["KillAura.pingComp"] = { 0, 3, 0.25 },
    ["KillAura.critFall"] = { 1, 6, 1 },
    ["KillAura.immuneMisses"] = { 1, 8, 1 },
    ["KillAura.immuneSecs"] = { 0.5, 10, 0.5 },
    ["KillAura.freshSecs"] = { 0, 15, 1 },
    ["Nuker.peekReach"] = { 0, 6, 1 },
    ["Nuker.bedReach"] = { 1, 6, 0.5 },
    ["Nuker.bedEye"] = { 0.6, 0.95, 0.05 },
    ["KillAura.critWait"] = { 0, 40, 1 },
    ["Interface.size"] = { 0.5, 2.5, 0.05 },
    ["AutoClicker.cps"] = { 0, 20, 1 },
    ["Interface.bgAlpha"] = { 0, 1, 0.05 },
    ["ViewModel.x"] = { -1, 1, 0.02 },
    ["ViewModel.y"] = { -1, 1, 0.02 },
    ["ViewModel.z"] = { -1, 1, 0.02 },
    ["KillAura.hitVolume"] = { 0, 3, 0.1 },
    ["TexturePack.invAlpha"] = { 0, 1, 0.05 },
    ["TexturePack.slotAlpha"] = { 0, 1, 0.05 },
    ["KillAura.aimLeadTicks"] = { 0, 3, 1 },
    ["KillAura.targets"] = { 1, 3, 1 },
    ["KillAura.mode"] = { 1, 2, 1 },
    ["KillAura.switchTicks"] = { 2, 20, 1 },
    ["WallESP.range"] = { 20, 400, 10 },
    ["WallESP.maxPlayers"] = { 1, 24, 1 },
    ["WallESP.alpha"] = { 0, 0.8, 0.05 },
    ["WallESP.skinPlayers"] = { 0, 10, 1 },
    ["WallESP.skinRange"] = { 8, 400, 4 },
    ["BedDefender.layers"] = { 1, 3, 1 },
    ["BedDefender.reach"] = { 3, 4.5, 0.1 },
    ["BedDefender.placeDelay"] = { 1, 10, 1 },
    ["NoFall.minFall"] = { 1, 6, 0.5 },
    ["NoFall.mode"] = { 1, 5, 1 },
    ["AntiVoid.drop"] = { 1, 12, 1 },
    ["AntiVoid.maxBack"] = { 8, 96, 4 },
    ["AntiVoid.cooldown"] = { 2, 40, 1 },
    ["AntiVoid.maxJump"] = { 2, 11, 0.5 },
    ["Fly.up"] = { 0.05, 1.5, 0.05 },
    ["Fly.down"] = { 0.05, 1.5, 0.05 },
    ["Fly.burst"] = { 1, 20, 1 },
    ["Fly.rest"] = { 0, 20, 1 },
    ["Fly.chaseRange"] = { 4, 48, 1 },
    ["Fly.chaseOffset"] = { -3, 3, 0.5 },
    ["Fly.spoof"] = { 1, 8, 1 },
    ["Fly.fallCap"] = { 0.5, 2.9, 0.1 },
    ["Fly.fallHoldTicks"] = { 10, 200, 10 },
    ["Fly.fallHoldDist"] = { 2, 10, 0.5 },
    ["Scaffold.viewMode"] = { 0, 2, 1 },
    ["Scaffold.pitch"] = { 60, 90, 1 },
    ["Scaffold.placeDelay"] = { 0, 4, 1 },
    ["Scaffold.lookahead"] = { 0, 6, 0.5 },
    ["Scaffold.needTicks"] = { 2, 20, 1 },
    ["Scaffold.holdTicks"] = { 0, 20, 1 },
    ["Nuker.range"] = { 1, 6, 0.5 },
    ["Nuker.breakSlack"] = { 0, 3, 1 },
    ["Nuker.confirmTicks"] = { 10, 60, 5 },
    ["Nuker.toolMax"] = { 1, 4, 1 },
    ["Scaffold.minBlocks"] = { 0, 256, 8 },
    ["Scaffold.buyTo"] = { 16, 512, 16 },
    ["AntiKnockback.horizontal"] = { 0, 1, 0.05 },
    ["Animations.speed"] = { 0.1, 6, 0.1 },
    ["Animations.amount"] = { 0.3, 1.5, 0.05 },
    ["Animations.hitTime"] = { 0.2, 1.5, 0.05 },
    ["SwordGlow.thickness"] = { 0.02, 0.2, 0.01 },
    ["SwordGlow.opacity"] = { 0.1, 1, 0.05 },
    ["Speed.factor"] = { 1, 3, 0.05 },
    ["Speed.velocity"] = { 0.05, 10, 0.05 },
    ["Speed.step"] = { 0, 10, 0.05 },
    ["Speed.dmgFactor"] = { 1, 4, 0.1 },
    ["Speed.dmgTime"] = { 0.1, 3, 0.1 },
    ["Speed.spoof"] = { 1, 8, 1 },
    ["Fly.maxSpeed"] = { 0, 1, 0.05 },
    ["Cape.fps"] = { 1, 30, 1 },
    ["Spammer.interval"] = { 3, 60, 1 },
    ["FlagDetect.duration"] = { 1, 10, 0.5 },
    ["FlagDetect.catchGap"] = { 0.5, 10, 0.5 },
    ["FlagDetect.catchAfter"] = { 0.2, 3, 0.1 },
    ["FlagDetect.catchStep"] = { 0.05, 1, 0.05 },
    ["FlagDetect.catchGiveUp"] = { 1, 10, 0.5 },
    ["FlagDetect.spotRange"] = { 0, 4, 0.5 },
    ["FlagDetect.spotDrop"] = { 0, 10, 0.5 },
    ["FlagDetect.maxSetback"] = { 5, 60, 5 },
    ["Spammer.auraWindow"] = { 0.2, 3, 0.1 },
    ["Fly.freeze"] = { 0, 6, 0.5 },
    ["Fly.boost"] = { 0.2, 3, 0.05 },
    ["Fly.decay"] = { 0.9, 1, 0.005 },
    ["Fly.boostTime"] = { 0, 10, 0.5 },
    ["Fly.maxGap"] = { 1, 20, 0.5 },
    ["Fly.touchAfter"] = { 1, 5.4, 0.1 },
    ["GlowESP.thickness"] = { 0.02, 1, 0.01 },
    ["GlowESP.size"] = { 0.5, 2, 0.05 },
    ["GlowESP.layers"] = { 1, 8, 1 },
    ["GlowESP.radius"] = { 0.05, 2, 0.05 },
    ["GlowESP.opacity"] = { 0.05, 1, 0.05 },
    ["GlowESP.range"] = { 20, 250, 5 },
    ["GlowESP.maxPlayers"] = { 1, 20, 1 },
    ["Fly.touchEarly"] = { 0.5, 5, 0.1 },
    ["Fly.edgeLook"] = { 1, 10, 0.5 },
    ["Fly.touchTicks"] = { 1, 20, 1 },
    ["Fly.touchDrop"] = { 1, 30, 1 },
    ["Fly.eggPitch"] = { 0, 90, 1 },
    ["Fly.eggRadius"] = { 2, 12, 1 },
    ["Fly.eggWait"] = { 0.5, 5, 0.1 },
    ["Fly.eggKeep"] = { 0, 16, 1 },
    ["AutoQueue.delay"] = { 0, 30, 0.5 },
    ["Spider.maxKick"] = { 0.42, 1.3, 0.01 },
    ["Spider.clearance"] = { 0, 1, 0.05 },
    ["Step.height"] = { 0.6, 2.5, 0.1 },
    ["Scoreboard.margin"] = { 0, 60, 1 },
    ["AutoBridge.delay"] = { 1, 10, 1 },
    ["AutoBridge.sneakHold"] = { 0, 10, 1 },
    ["MidAir.voidDepth"] = { 1, 40, 1 },
    ["MidAir.slack"] = { 0, 20, 1 },
    ["MidAir.ghostSecs"] = { 1, 60, 0.1 },
    ["MidAir.maxRide"] = { 2, 17, 0.5 },
    ["MidAir.followCap"] = { 4, 24, 1 },
    ["MidAir.catchHop"] = { 0.5, 9, 0.5 },
    ["MidAir.catchStep"] = { 0.1, 1, 0.05 },
    ["AimAssist.range"] = { 2, 8, 0.1 },
    ["AimAssist.fov"] = { 10, 360, 5 },
    ["AimAssist.speed"] = { 0.02, 1, 0.01 },
    ["AimAssist.holdSecs"] = { 0, 3, 0.1 },
    ["Reach.range"] = { 3, 8, 0.1 },
    ["Reach.keep"] = { 1, 4.5, 0.1 },
    ["Reach.step"] = { 0.1, 1.5, 0.05 },
    ["Step.clearance"] = { 0, 0.5, 0.05 },
    ["Scaffold.towerPitch"] = { 60, 90, 1 },
    ["Scaffold.rotateHold"] = { 1, 40, 1 },
    ["Interface.logoAlpha"] = { 0, 0.9, 0.05 },
    ["Scaffold.aimWait"] = { 0, 6, 1 },
    ["AutoQueue.retry"] = { 5, 120, 1 },
    ["Fly.floor"] = { 0.1, 1.5, 0.05 },
    ["HighJump.velocity"] = { 0.42, 20, 0.1 },
    ["HighJump.fallBudget"] = { 0, 3, 0.1 },
    ["ItemReach.range"] = { 1, 8, 0.5 },
    ["ItemReach.step"] = { 0.1, 1, 0.05 },
    ["ItemReach.stopAt"] = { 0, 2, 0.1 },
    ["ItemReach.holdTicks"] = { 2, 40, 1 },
    ["ItemReach.maxDy"] = { 0, 3, 0.25 },
    ["ItemReach.budget"] = { 1, 12, 0.5 },
    ["FakeLag.hold"] = { 1, 20, 1 },
    ["FakeLag.gap"] = { 1, 20, 1 },
    ["FakeLag.maxDist"] = { 0.3, 6, 0.1 },
    ["FakeLag.range"] = { 2, 32, 1 },
    ["FakeLag.settle"] = { 0, 40, 1 },
    ["FakeLag.recover"] = { 0.5, 10, 0.5 },
    ["RandomStrafe.range"] = { 1, 12, 0.5 },
    ["RandomStrafe.minTime"] = { 0.05, 2, 0.05 },
    ["RandomStrafe.maxTime"] = { 0.05, 2, 0.05 },
    ["RandomStrafe.pauseChance"] = { 0, 1, 0.05 },
    ["RandomStrafe.flipChance"] = { 0, 1, 0.05 },
    ["Dodge.range"] = { 2, 16, 0.5 },
    ["Dodge.push"] = { 0, 3, 0.1 },
    ["Dodge.attackPush"] = { 0, 3, 0.1 },
    ["Dodge.step"] = { 0.05, 1.5, 0.05 },
    ["Dodge.reaim"] = { 5, 180, 5 },
    ["Dodge.swingRange"] = { 1, 10, 0.5 },
    ["Dodge.hitPush"] = { 0.5, 4, 0.25 },
    ["Dodge.hitTime"] = { 0.1, 3, 0.1 },
    ["Dodge.budget"] = { 1, 12, 0.5 },
    ["NoFall.fallBudget"] = { 0, 3, 0.1 },
    ["NoFall.holdCap"] = { 3, 11, 0.5 },
    ["Gravity.factor"] = { 0.1, 3, 0.05 },
    ["FastBuy.delay"] = { 0, 1, 0.05 },
    ["AutoUpgrade.range"] = { 1, 8, 0.5 },
    ["AutoUpgrade.gap"] = { 0.1, 2, 0.05 },
    ["InvManager.gap"] = { 0.05, 2, 0.05 },
    ["InvManager.delay"] = { 0, 3, 0.1 },
    ["Keystrokes.x"] = { 0, 1, 0.01 },
    ["Keystrokes.y"] = { 0, 1, 0.01 },
    ["Keystrokes.size"] = { 18, 80, 1 },
    ["ChinaHat.radius"] = { 0.3, 3, 0.05 },
    ["ChinaHat.height"] = { 0.1, 2, 0.05 },
    ["ChinaHat.transparency"] = { 0, 0.95, 0.05 },
    ["ChinaHat.segments"] = { 6, 48, 1 },
    ["InvManager.swordSlot"] = { 0, 9, 1 },
    ["InvManager.blockSlot"] = { 0, 9, 1 },
    ["InvManager.bowSlot"] = { 0, 9, 1 },
    ["InvManager.pickSlot"] = { 0, 9, 1 },
    ["InvManager.axeSlot"] = { 0, 9, 1 },
    ["FastBuy.rate"] = { 1, 20, 1 },
    ["HighJump.hold"] = { 1, 20, 1 },
    ["HighJump.kbHold"] = { 1, 20, 1 },
    ["HighJump.fbKeep"] = { 1, 16, 1 },
    ["HighJump.fbDist"] = { 0, 1.9, 0.1 },
    ["FireballFly.blastDist"] = { 0, 1.9, 0.1 },
    ["FireballFly.edgeDist"] = { 1.6, 1.95, 0.05 },
    ["FireballFly.speed"] = { 0.2, 6, 0.1 },
    ["RemoteBuy.count"] = { 1, 16, 1 },
    ["RemoteBuy.maxRange"] = { 8, 400, 4 },
    ["RemoteBuy.voidLimit"] = { 1, 5.5, 0.25 },
    ["RemoteBuy.standoff"] = { 2, 7.5, 0.5 },
    ["RemoteBuy.burst"] = { 0, 12, 1 },
    ["RemoteBuy.burstStep"] = { 0.1, 1.5, 0.1 },
    ["RemoteBuy.step"] = { 0.1, 1, 0.05 },
    ["FireballFly.ticks"] = { 1, 90, 1 },
    ["FireballFly.rate"] = { 0.1, 1, 0.05 },
    ["FireballFly.burst"] = { 0, 20, 1 },
    ["FireballFly.airLimit"] = { 1, 5.5, 0.25 },
    ["FireballFly.lift"] = { 0, 3, 0.05 },
    ["FireballFly.height"] = { 0, 3, 0.1 },
    ["FireballFly.pitch"] = { 30, 90, 1 },
    ["FireballFly.keep"] = { 1, 16, 1 },
    ["Snowflake.count"] = { 10, 300, 5 },
    ["Snowflake.speed"] = { 0.2, 4, 0.1 },
    ["Snowflake.size"] = { 0.4, 3, 0.1 },
    ["Snowflake.wind"] = { -2, 2, 0.1 },
    ["Snowflake.sway"] = { 0, 3, 0.1 },
    ["Snowflake.alpha"] = { 0, 0.9, 0.05 },
    ["Snowflake.endDay"] = { 1, 31, 1 },
    ["ESPPreview.spin"] = { 0, 180, 5 },
    ["ESPPreview.width"] = { 180, 320, 10 },
    ["ESPPreview.ox"] = { -2000, 2000, 1 },
    ["ESPPreview.oy"] = { -1200, 1200, 1 },
    ["HighJump.waterReach"] = { 2, 7.5, 0.1 },
    ["HighJump.kbVelocity"] = { 0.42, 20, 0.1 },
    ["HighJump.kbMin"] = { 0, 2, 0.05 },
    ["HighJump.fbCooldown"] = { 0.5, 10, 0.5 },
    ["Fly.dmgSpeed"] = { 0.2, 3, 0.05 },
    ["Fly.govRate"] = { 0.1, 1, 0.05 },
    ["Fly.govBurst"] = { 0, 20, 1 },
    ["Fly.dmgTime"] = { 0.1, 3, 0.1 },
    ["AutoLeave.delay"] = { 0, 15, 0.5 },
    ["Fly.resyncGap"] = { 2, 20, 1 },
    ["Fly.resyncAfter"] = { 0.5, 3, 0.1 },
    ["AntiKnockback.vertical"] = { 0, 1, 0.05 },
    ["SilentBow.range"] = { 10, 200, 5 },
    ["SilentBow.fov"] = { 10, 180, 5 },
    ["SilentBow.minPower"] = { 0, 1, 0.05 },
    ["SilentBow.speed"] = { 1, 6, 0.1 },
    ["SilentBow.holdTicks"] = { 0, 6, 1 },
    ["Trajectories.thickness"] = { 1, 5, 1 },
}

local function specFor(mod, key, v)
    local sp = SPEC[mod.name .. "." .. key]
    if sp then
        return sp[1], sp[2], sp[3]
    end
    if floor(v) == v then
        return 0, max(10, v * 2), 1
    end
    return 0, max(1, v * 2), 0.05
end

local COL = {
    bg = Color3.fromRGB(12, 10, 10),
    panel = Color3.fromRGB(18, 13, 13),
    card = Color3.fromRGB(23, 16, 16),
    cardHover = Color3.fromRGB(34, 18, 18),
    stroke = Color3.fromRGB(70, 8, 8),
    text = Color3.fromRGB(215, 215, 215),
    sub = Color3.fromRGB(143, 143, 143),
    accent = Theme.red,
    hot = Color3.fromRGB(230, 30, 30),
    off = Color3.fromRGB(42, 28, 28),
}

local Menu = { open = false, listening = nil, category = nil, cards = {}, dragSlider = nil, catButtons = {} }
hookState.menuCol = COL

hookState.menu = Menu
if not hookState.uiGate then
    local origAny = UIState.any
    hookState.origUIAny = origAny
    UIState.any = function(...)
        local m = hookState.menu
        if m and m.open then
            return true
        end
        return origAny(...)
    end
    hookState.uiGate = true
end

local function mk(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props) do
        o[k] = v
    end
    o.Parent = parent
    return o
end

local function round(o, r)
end

local menuGui = mk("ScreenGui", {
    Name = "isreal_menu",
    ResetOnSpawn = false,
    IgnoreGuiInset = true,
    DisplayOrder = 1000,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    Enabled = false,
}, gui.Parent)

local menuScale = mk("UIScale", { Scale = 1 }, menuGui)
hookState.menuScale = menuScale
hookState.menuIsOpen = function()
    return Menu.open
end

local win = mk("Frame", {
    AnchorPoint = Vector2.new(0.5, 0.5),
    Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(640, 420),
    BackgroundColor3 = COL.bg,
    BackgroundTransparency = 0.08,
    BorderSizePixel = 0,
}, menuGui)
round(win, 10)
hookState.menuWin = win
mk("UIStroke", { Color = COL.stroke, Thickness = 1 }, win)
mk("Frame", {
    Name = "accentStrip",
    Size = UDim2.new(0, 2, 1, 0),
    BackgroundColor3 = Theme.red,
    BorderSizePixel = 0,
    ZIndex = 3,
}, win)

local titleBar = mk("Frame", {
    Size = UDim2.new(1, 0, 0, 44),
    BackgroundTransparency = 1,
}, win)
mk("TextLabel", {
    BackgroundTransparency = 1,
    Position = UDim2.fromOffset(18, 0),
    Size = UDim2.new(0, 200, 1, 0),
    Font = Enum.Font.ArialBold,
    TextSize = 17,
    TextXAlignment = Enum.TextXAlignment.Left,
    Name = "title",
    TextColor3 = COL.text,
    RichText = true,
    Text = "",
}, titleBar)

local sidebar = mk("Frame", {
    Position = UDim2.fromOffset(10, 48),
    Size = UDim2.new(0, 130, 1, -58),
    BackgroundColor3 = COL.panel,
    BorderSizePixel = 0,
}, win)
round(sidebar, 8)
mk("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, sidebar)
mk("UIPadding", { PaddingTop = UDim.new(0, 8), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }, sidebar)

local content = mk("ScrollingFrame", {
    Position = UDim2.fromOffset(150, 48),
    Size = UDim2.new(1, -160, 1, -58),
    BackgroundTransparency = 1,
    BorderSizePixel = 0,
    ScrollBarThickness = 4,
    ScrollBarImageColor3 = COL.stroke,
    CanvasSize = UDim2.new(),
    AutomaticCanvasSize = Enum.AutomaticSize.Y,
}, win)
mk("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, content)
mk("UIPadding", { PaddingRight = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8) }, content)

do
    local dragging, startPos, startMouse
    titleBar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging = true
            startPos = win.Position
            startMouse = input.Position
        end
    end)
    Menu.winDragMove = UserInputService.InputChanged:Connect(function(input)
        if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
            local d = (input.Position - startMouse) / menuScale.Scale
            win.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end)
    Menu.winDragEnd = UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging = false
        end
    end)
end

local function makeSwitch(parent)
    local track = mk("Frame", {
        Size = UDim2.fromOffset(34, 18),
        BackgroundColor3 = COL.off,
        BorderSizePixel = 0,
    }, parent)
    round(track, 9)
    local knob = mk("Frame", {
        Size = UDim2.fromOffset(14, 14),
        Position = UDim2.fromOffset(2, 2),
        BackgroundColor3 = COL.text,
        BorderSizePixel = 0,
    }, track)
    round(knob, 7)
    return track, function(on)
        track.BackgroundColor3 = on and Theme.red or COL.off
        knob.Position = on and UDim2.fromOffset(18, 2) or UDim2.fromOffset(2, 2)
    end
end

local function prettyName(key)
    local out = key:gsub("(%l)(%u)", "%1 %2")
    return out:lower()
end

local function formatNum(v, step)
    if step >= 1 then
        return tostring(floor(v + 0.5))
    elseif step >= 0.1 then
        return string.format("%.1f", v)
    end
    return string.format("%.2f", v)
end

Menu.rainbow = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Color3.fromHSV(0, 1, 1)),
    ColorSequenceKeypoint.new(1 / 6, Color3.fromHSV(1 / 6, 1, 1)),
    ColorSequenceKeypoint.new(2 / 6, Color3.fromHSV(2 / 6, 1, 1)),
    ColorSequenceKeypoint.new(3 / 6, Color3.fromHSV(3 / 6, 1, 1)),
    ColorSequenceKeypoint.new(4 / 6, Color3.fromHSV(4 / 6, 1, 1)),
    ColorSequenceKeypoint.new(5 / 6, Color3.fromHSV(5 / 6, 1, 1)),
    ColorSequenceKeypoint.new(1, Color3.fromHSV(1, 1, 1)),
})

function Menu.buildColorRow(card, mod, key, row, order)
    local h, sat, val = mod.settings[key]:ToHSV()
    local swatch = mk("TextButton", {
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, -14, 0.5, 0),
        Size = UDim2.fromOffset(40, 16),
        BorderSizePixel = 0,
        AutoButtonColor = false,
        Text = "",
    }, row)
    mk("UIStroke", { Color = COL.stroke, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, swatch)
    local hexLabel = mk("TextLabel", {
        BackgroundTransparency = 1,
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, -62, 0.5, 0),
        Size = UDim2.fromOffset(70, 16),
        Font = Theme.font,
        TextSize = 13,
        TextXAlignment = Enum.TextXAlignment.Right,
        TextColor3 = COL.sub,
    }, row)
    local panel = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 104),
        BackgroundTransparency = 1,
        LayoutOrder = order,
        Visible = false,
    }, card.settings)
    local sv = mk("Frame", {
        Position = UDim2.fromOffset(14, 4),
        Size = UDim2.fromOffset(170, 80),
        BorderSizePixel = 0,
    }, panel)
    local white = mk("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, sv)
    mk("UIGradient", { Transparency = NumberSequence.new(0, 1) }, white)
    local black = mk("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), BorderSizePixel = 0 }, sv)
    mk("UIGradient", { Transparency = NumberSequence.new(1, 0), Rotation = 90 }, black)
    local svDot = mk("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Size = UDim2.fromOffset(6, 6),
        BackgroundTransparency = 1,
        ZIndex = 3,
    }, sv)
    mk("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 1 }, svDot)
    local hue = mk("Frame", {
        Position = UDim2.fromOffset(14, 90),
        Size = UDim2.fromOffset(170, 8),
        BackgroundColor3 = Color3.new(1, 1, 1),
        BorderSizePixel = 0,
    }, panel)
    mk("UIGradient", { Color = Menu.rainbow }, hue)
    local hueDot = mk("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0, 0.5),
        Size = UDim2.new(0, 3, 1, 4),
        BackgroundColor3 = Color3.new(1, 1, 1),
        BorderSizePixel = 0,
        ZIndex = 3,
    }, hue)
    local hexBox = mk("TextBox", {
        Position = UDim2.fromOffset(196, 4),
        Size = UDim2.fromOffset(84, 22),
        BackgroundColor3 = COL.bg,
        BorderSizePixel = 0,
        ClearTextOnFocus = false,
        Font = Theme.font,
        TextSize = 13,
        TextColor3 = COL.text,
        Text = "",
    }, panel)
    mk("UIStroke", { Color = COL.stroke, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, hexBox)
    local reset = mk("TextButton", {
        Position = UDim2.fromOffset(196, 32),
        Size = UDim2.fromOffset(84, 22),
        BackgroundColor3 = COL.panel,
        BorderSizePixel = 0,
        AutoButtonColor = false,
        Font = Theme.font,
        TextSize = 13,
        TextColor3 = COL.sub,
        Text = "reset",
    }, panel)
    mod.colorDefaults = mod.colorDefaults or {}
    local default = mod.colorDefaults[key]

    local function show()
        local c = Color3.fromHSV(h, sat, val)
        swatch.BackgroundColor3 = c
        hexLabel.Text = "#" .. c:ToHex():upper()
        hexBox.Text = c:ToHex():upper()
        sv.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
        svDot.Position = UDim2.fromScale(sat, 1 - val)
        hueDot.Position = UDim2.fromScale(h, 0.5)
    end
    local function commit()
        mod.settings[key] = Color3.fromHSV(h, sat, val)
        show()
        hudDirty = true
        configChanged()
    end
    show()

    local function grab(frame, fn)
        local drag = {
            apply = function()
                local m = UserInputService:GetMouseLocation()
                local ax = clamp((m.X - frame.AbsolutePosition.X) / max(frame.AbsoluteSize.X, 1), 0, 1)
                local ay = clamp((m.Y - frame.AbsolutePosition.Y) / max(frame.AbsoluteSize.Y, 1), 0, 1)
                fn(ax, ay)
                commit()
            end,
        }
        local hit = mk("TextButton", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Text = "", ZIndex = 4 }, frame)
        hit.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 then
                Menu.dragSlider = drag
                drag.apply()
            end
        end)
    end
    grab(sv, function(ax, ay)
        sat, val = ax, 1 - ay
    end)
    grab(hue, function(ax)
        h = min(ax, 0.999)
    end)
    hexBox.FocusLost:Connect(function()
        local txt = hexBox.Text:gsub("#", ""):gsub("%s", "")
        local ok, c = pcall(Color3.fromHex, txt)
        if ok and #txt == 6 then
            h, sat, val = c:ToHSV()
            commit()
        else
            show()
        end
    end)
    reset.MouseButton1Click:Connect(function()
        if default then
            h, sat, val = default:ToHSV()
            commit()
        end
    end)
    swatch.MouseButton1Click:Connect(function()
        panel.Visible = not panel.Visible
    end)
end

function Menu.buildChoiceRow(card, mod, key, row, order)
    local btn = mk("TextButton", {
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, -14, 0.5, 0),
        Size = UDim2.new(0.5, 0, 0, 22),
        BackgroundColor3 = COL.bg,
        BorderSizePixel = 0,
        AutoButtonColor = false,
        TextSize = 14,
        TextColor3 = COL.text,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "",
    }, row)
    mk("UIPadding", { PaddingLeft = UDim.new(0, 6) }, btn)
    mk("UIStroke", { Color = COL.stroke, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, btn)
    local arrow = mk("TextLabel", {
        BackgroundTransparency = 1,
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -6, 0, 0),
        Size = UDim2.new(0, 12, 1, 0),
        Font = Enum.Font.ArialBold,
        TextSize = 12,
        TextColor3 = COL.sub,
        Text = "v",
    }, btn)
    local list = mod.choices[key]
    local holder = mk("Frame", {
        Size = UDim2.new(1, 0, 0, min(#list, 8) * 24 + 6),
        BackgroundTransparency = 1,
        LayoutOrder = order,
        Visible = false,
    }, card.settings)
    local panel = mk("ScrollingFrame", {
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -14, 0, 0),
        Size = UDim2.new(0.5, 0, 1, -6),
        BackgroundColor3 = COL.bg,
        BorderSizePixel = 0,
        ScrollBarThickness = 3,
        ScrollBarImageColor3 = Theme.red,
        CanvasSize = UDim2.new(),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, holder)
    mk("UIStroke", { Color = COL.stroke, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, panel)
    mk("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, panel)
    local options = {}
    local function fontOf(name)
        local ok, f = pcall(function()
            return Enum.Font[name]
        end)
        return ok and f or Enum.Font.Arial
    end
    local function show()
        local cur = mod.settings[key]
        btn.Text = cur
        btn.Font = fontOf(cur)
        for name, o in pairs(options) do
            local sel = name == cur
            o.BackgroundColor3 = sel and COL.cardHover or COL.panel
            o.TextColor3 = sel and Theme.hot or COL.text
        end
    end
    for idx, name in ipairs(list) do
        local o = mk("TextButton", {
            Size = UDim2.new(1, 0, 0, 24),
            BackgroundColor3 = COL.panel,
            BorderSizePixel = 0,
            AutoButtonColor = false,
            Font = fontOf(name),
            TextSize = 14,
            TextColor3 = COL.text,
            TextXAlignment = Enum.TextXAlignment.Left,
            Text = name,
            LayoutOrder = idx,
        }, panel)
        mk("UIPadding", { PaddingLeft = UDim.new(0, 8) }, o)
        options[name] = o
        o.MouseButton1Click:Connect(function()
            mod.settings[key] = name
            holder.Visible = false
            arrow.Text = "v"
            show()
            hudDirty = true
            configChanged()
        end)
    end
    btn.MouseButton1Click:Connect(function()
        holder.Visible = not holder.Visible
        arrow.Text = holder.Visible and "^" or "v"
    end)
    show()
end

function Menu.setBlur(on)
    local ifs = Modules.Interface and Modules.Interface.settings
    local want = on and ifs ~= nil and ifs.blur
    local b = Menu.blur
    if want and not (b and b.Parent) then
        b = Instance.new("BlurEffect")
        b.Name = "BrutalityBlur"
        b.Size = 0
        b.Parent = workspace.CurrentCamera
        Menu.blur = b
    end
    if not (b and b.Parent) then
        return
    end
    local tw = game:GetService("TweenService"):Create(b, TweenInfo.new(0.2), { Size = want and 14 or 0 })
    tw:Play()
    if not want then
        tw.Completed:Connect(function()
            if Menu.blur == b and not Menu.open then
                b:Destroy()
                Menu.blur = nil
            end
        end)
    end
end

function Menu.makeHandles()
    if Menu.handles then
        return
    end
    Menu.handles = {}
    for _, key in ipairs({ "wm", "arr", "keys" }) do
        local h = mk("TextButton", {
            Name = "drag_" .. key,
            BackgroundColor3 = Theme.red,
            BackgroundTransparency = 0.85,
            BorderSizePixel = 0,
            AutoButtonColor = false,
            Text = "",
            Visible = false,
            ZIndex = 20,
        }, gui)
        mk("UIStroke", { Color = Theme.red, Thickness = 1, Transparency = 0.2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, h)
        h.InputBegan:Connect(function(input)
            if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
                return
            end
            local m = UserInputService:GetMouseLocation()
            if key == "keys" then
                local ks = Modules.Keystrokes
                if not (ks and ks.enabled) then
                    return
                end
                local vp = camera.ViewportSize
                Menu.hudDrag = { key = key, ks = ks, mx = m.X, my = m.Y, ox = ks.settings.x * vp.X, oy = ks.settings.y * vp.Y }
                return
            end
            local ifs = Modules.Interface and Modules.Interface.settings
            if not ifs then
                return
            end
            Menu.hudDrag = { key = key, mx = m.X, my = m.Y, ox = ifs[key .. "X"] or 0, oy = ifs[key .. "Y"] or 0 }
        end)
        Menu.handles[key] = h
    end
end

function Menu.updateHandles()
    if not Menu.handles then
        return
    end
    local show = Menu.open and HUD.visible
    local base = gui.AbsolutePosition
    local rects = {}
    if watermark.Visible then
        rects.wm = { watermark.AbsolutePosition, watermark.AbsoluteSize }
    end
    local x0, y0, x1, y1
    for _, row in ipairs(rowCache) do
        local l = row.label
        if l.Visible and l.TextTransparency < 0.9 then
            local p, sz = l.AbsolutePosition, l.AbsoluteSize
            x0 = x0 and min(x0, p.X) or p.X
            y0 = y0 and min(y0, p.Y) or p.Y
            x1 = x1 and max(x1, p.X + sz.X) or p.X + sz.X
            y1 = y1 and max(y1, p.Y + sz.Y) or p.Y + sz.Y
        end
    end
    if x0 then
        rects.arr = { Vector2.new(x0, y0), Vector2.new(x1 - x0, y1 - y0) }
    end
    local ks = Modules.Keystrokes
    local kroot = ks and ks.enabled and ks.ui and ks.ui.root
    if kroot and kroot.Parent then
        rects.keys = { kroot.AbsolutePosition, kroot.AbsoluteSize }
    end
    for key, h in pairs(Menu.handles) do
        local r = rects[key]
        h.Visible = show and r ~= nil
        if h.Visible then
            h.Position = UDim2.fromOffset(r[1].X - base.X - 3, r[1].Y - base.Y - 3)
            h.Size = UDim2.fromOffset(r[2].X + 6, r[2].Y + 6)
            h.BackgroundColor3 = Theme.red
        end
    end
end

local function buildSettings(card)
    local mod = card.mod
    local keys = {}
    for k, v in pairs(mod.settings or {}) do
        local t = type(v)
        if (t == "boolean" or t == "number" or t == "string" or typeof(v) == "Color3") and not (mod.hidden and mod.hidden[k]) then
            keys[#keys + 1] = k
        end
    end
    local function group(k)
        local v = mod.settings[k]
        if type(v) == "string" then
            return 1
        elseif type(v) == "boolean" then
            return 2
        elseif type(v) == "number" then
            return 3
        end
        return 4
    end
    table.sort(keys, function(a, b)
        local ga, gb = group(a), group(b)
        if ga ~= gb then
            return ga < gb
        end
        return a < b
    end)
    local counts = { 0, 0, 0, 0 }
    for _, k in ipairs(keys) do
        local g = group(k)
        counts[g] = counts[g] + 1
    end
    local folding = #keys > 6
    local GROUP_NAMES = { nil, "switches", "sliders", "colors" }
    local sections = {}
    local lastGroup
    local order = 0
    for i, key in ipairs(keys) do
        local g = group(key)
        if folding and g ~= lastGroup and g > 1 then
            lastGroup = g
            order = order + 2
            local sec = { rows = {}, open = counts[g] <= 3 }
            sections[g] = sec
            local head = mk("TextButton", {
                Size = UDim2.new(1, 0, 0, 24),
                BackgroundTransparency = 1,
                AutoButtonColor = false,
                Font = Enum.Font.Arial,
                TextSize = 12,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextColor3 = COL.sub,
                Text = "",
                LayoutOrder = order,
            }, card.settings)
            mk("UIPadding", { PaddingLeft = UDim.new(0, 14) }, head)
            local function label()
                head.Text = (sec.open and "v  " or ">  ") .. GROUP_NAMES[g] .. " (" .. counts[g] .. ")"
            end
            label()
            head.MouseButton1Click:Connect(function()
                sec.open = not sec.open
                label()
                for _, r in ipairs(sec.rows) do
                    r.Visible = sec.open
                end
            end)
        end
        order = order + 2
        local row = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 28),
            BackgroundTransparency = 1,
            LayoutOrder = order,
        }, card.settings)
        local sec = folding and sections[g]
        if sec then
            sec.rows[#sec.rows + 1] = row
            row.Visible = sec.open
        end
        mk("TextLabel", {
            BackgroundTransparency = 1,
            Position = UDim2.fromOffset(14, 0),
            Size = UDim2.new(0.45, 0, 1, 0),
            Font = Enum.Font.Arial,
            TextSize = 13,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextColor3 = COL.sub,
            Text = prettyName(key),
        }, row)
        local v = mod.settings[key]
        if typeof(v) == "Color3" then
            Menu.buildColorRow(card, mod, key, row, order + 1)
        elseif type(v) == "string" and mod.choices and mod.choices[key] then
            Menu.buildChoiceRow(card, mod, key, row, order + 1)
        elseif type(v) == "string" then
            local box = mk("TextBox", {
                AnchorPoint = Vector2.new(1, 0.5),
                Position = UDim2.new(1, -14, 0.5, 0),
                Size = UDim2.new(0.5, 0, 0, 22),
                BackgroundColor3 = COL.bg,
                BorderSizePixel = 0,
                ClearTextOnFocus = false,
                Font = Theme.font,
                TextSize = 13,
                TextColor3 = COL.text,
                PlaceholderColor3 = COL.sub,
                PlaceholderText = key == "image" and "file or folder in brutality/images"
                    or key == "invImage" and "file in brutality/images"
                    or key == "hitSound" and "file in brutality/sounds"
                    or key == "player" and "minecraft name or uuid" or "",
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
                Text = v,
            }, row)
            mk("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6) }, box)
            local edge = mk("UIStroke", {
                Color = COL.stroke,
                Thickness = 1,
                ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
            }, box)
            box.Focused:Connect(function()
                edge.Color = Theme.hot
            end)
            box.FocusLost:Connect(function()
                edge.Color = COL.stroke
                local val = box.Text:gsub("^%s+", ""):gsub("%s+$", "")
                box.Text = val
                if mod.settings[key] ~= val then
                    mod.settings[key] = val
                    hudDirty = true
                    configChanged()
                    if mod.onSetting then
                        task.spawn(function()
                            pcall(mod.onSetting, mod, key)
                        end)
                    end
                end
            end)
        elseif type(v) == "boolean" then
            local track, set = makeSwitch(row)
            track.AnchorPoint = Vector2.new(1, 0.5)
            track.Position = UDim2.new(1, -14, 0.5, 0)
            set(v)
            local btn = mk("TextButton", {
                BackgroundTransparency = 1,
                Size = UDim2.fromScale(1, 1),
                Text = "",
            }, row)
            btn.MouseButton1Click:Connect(function()
                mod.settings[key] = not mod.settings[key]
                set(mod.settings[key])
                hudDirty = true
                configChanged()
            end)
        else
            local lo, hi, step = specFor(mod, key, v)
            local bar = mk("Frame", {
                AnchorPoint = Vector2.new(1, 0.5),
                Position = UDim2.new(1, -64, 0.5, 0),
                Size = UDim2.new(0.4, 0, 0, 6),
                BackgroundColor3 = COL.off,
                BorderSizePixel = 0,
            }, row)
            round(bar, 3)
            local fill = mk("Frame", {
                Size = UDim2.fromScale(0, 1),
                BackgroundColor3 = Theme.red,
                BorderSizePixel = 0,
            }, bar)
            round(fill, 3)
            local valueLabel = mk("TextBox", {
                BackgroundTransparency = 1,
                AnchorPoint = Vector2.new(1, 0),
                Position = UDim2.new(1, -14, 0, 0),
                Size = UDim2.new(0, 44, 1, 0),
                Font = Enum.Font.Arial,
                TextSize = 13,
                TextXAlignment = Enum.TextXAlignment.Right,
                TextColor3 = COL.text,
                ClearTextOnFocus = false,
            }, row)
            local function show(val)
                local a = hi > lo and (val - lo) / (hi - lo) or 0
                fill.Size = UDim2.fromScale(clamp(a, 0, 1), 1)
                valueLabel.Text = formatNum(val, step)
            end
            show(v)
            valueLabel.FocusLost:Connect(function()
                local n = tonumber((valueLabel.Text:gsub(",", ".")))
                if n then
                    n = clamp(floor(n / step + 0.5) * step, lo, hi)
                    if step >= 1 then
                        n = floor(n + 0.5)
                    end
                    if mod.settings[key] ~= n then
                        mod.settings[key] = n
                        hudDirty = true
                        configChanged()
                    end
                end
                show(mod.settings[key])
            end)
            local slider = {
                bar = bar,
                apply = function(x)
                    local a = clamp((x - bar.AbsolutePosition.X) / max(bar.AbsoluteSize.X, 1), 0, 1)
                    local val = lo + (hi - lo) * a
                    val = floor(val / step + 0.5) * step
                    val = clamp(val, lo, hi)
                    if step >= 1 then
                        val = floor(val + 0.5)
                    end
                    if mod.settings[key] ~= val then
                        mod.settings[key] = val
                        show(val)
                        hudDirty = true
                        configChanged()
                    end
                end,
            }
            local hit = mk("TextButton", {
                BackgroundTransparency = 1,
                AnchorPoint = Vector2.new(1, 0.5),
                Position = UDim2.new(1, -60, 0.5, 0),
                Size = UDim2.new(0.4, 8, 1, 0),
                Text = "",
            }, row)
            hit.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1 then
                    Menu.dragSlider = slider
                    slider.apply(input.Position.X)
                end
            end)
        end
    end
    card.built = true
end

local function refreshCard(card)
    local mod = card.mod
    card.setSwitch(mod.enabled)
    card.strip.Visible = mod.enabled
    card.strip.BackgroundColor3 = Theme.red
    card.name.TextColor3 = mod.enabled and Theme.hot or COL.text
    if Menu.listening == card then
        card.bind.Text = "..."
        card.bind.TextColor3 = Theme.red
    else
        card.bind.Text = mod.key and mod.key.Name or "none"
        card.bind.TextColor3 = COL.sub
    end
    local tag = mod.tag and mod.tag(mod) or ""
    card.tag.Text = tag or ""
end

local function refreshAllCards()
    for _, card in ipairs(Menu.cards) do
        if card.frame.Visible then
            refreshCard(card)
        end
    end
end

local function setExpanded(card, on)
    if on and not card.built then
        buildSettings(card)
    end
    card.expanded = on
    card.settings.Visible = on
    card.arrow.Text = on and "v" or ">"
end

local function showCategory(cat)
    Menu.category = cat
    if Menu.search and Menu.search.Text ~= "" then
        Menu.search.Text = ""
    end
    content.Visible = true
    if Menu.cfgPanel then
        Menu.cfgPanel.Visible = false
        Menu.cfgButton.BackgroundColor3 = COL.panel
        Menu.cfgButton.TextColor3 = COL.sub
    end
    for name, btn in pairs(Menu.catButtons) do
        local sel = name == cat
        btn.BackgroundColor3 = sel and COL.card or COL.panel
        btn.TextColor3 = sel and COL.text or COL.sub
    end
    for _, card in ipairs(Menu.cards) do
        card.frame.Visible = card.mod.category == cat
    end
    content.CanvasPosition = Vector2.zero
    refreshAllCards()
end

do
    local cats, seen = {}, {}
    for _, mod in ipairs(ModuleOrder) do
        local c = mod.category or "Other"
        if not seen[c] then
            seen[c] = true
            cats[#cats + 1] = c
        end
    end
    for i, cat in ipairs(cats) do
        local btn = mk("TextButton", {
            Size = UDim2.new(1, 0, 0, 32),
            BackgroundColor3 = COL.panel,
            BorderSizePixel = 0,
            AutoButtonColor = false,
            Font = Enum.Font.Arial,
            TextSize = 14,
            TextColor3 = COL.sub,
            Text = cat,
            LayoutOrder = i,
        }, sidebar)
        round(btn, 6)
        btn.MouseButton1Click:Connect(function()
            showCategory(cat)
        end)
        Menu.catButtons[cat] = btn
    end
    for i, mod in ipairs(ModuleOrder) do
        local frame = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundColor3 = COL.card,
            BorderSizePixel = 0,
            LayoutOrder = i,
            Visible = false,
        }, content)
        round(frame, 8)
        mk("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, frame)
        local header = mk("TextButton", {
            Size = UDim2.new(1, 0, 0, 42),
            BackgroundTransparency = 1,
            Text = "",
            LayoutOrder = 0,
            AutoButtonColor = false,
        }, frame)
        local arrow = mk("TextLabel", {
            BackgroundTransparency = 1,
            Position = UDim2.fromOffset(10, 0),
            Size = UDim2.new(0, 14, 1, 0),
            Font = Enum.Font.ArialBold,
            TextSize = 12,
            TextColor3 = COL.sub,
            Text = ">",
        }, header)
        mk("Frame", {
            Name = "strip",
            Size = UDim2.new(0, 2, 1, 0),
            BackgroundColor3 = Theme.red,
            BorderSizePixel = 0,
            Visible = false,
        }, header)
        mk("TextLabel", {
            Name = "modName",
            BackgroundTransparency = 1,
            Position = UDim2.fromOffset(30, 0),
            Size = UDim2.new(0, 140, 1, 0),
            Font = Enum.Font.Arial,
            TextSize = 15,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextColor3 = COL.text,
            Text = mod.name,
        }, header)
        local tag = mk("TextLabel", {
            BackgroundTransparency = 1,
            Position = UDim2.fromOffset(170, 0),
            Size = UDim2.new(1, -330, 1, 0),
            Font = Enum.Font.Arial,
            TextSize = 12,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextColor3 = COL.sub,
            Text = "",
        }, header)
        local bind = mk("TextButton", {
            AnchorPoint = Vector2.new(1, 0.5),
            Position = UDim2.new(1, -62, 0.5, 0),
            Size = UDim2.fromOffset(84, 24),
            BackgroundColor3 = COL.panel,
            BorderSizePixel = 0,
            AutoButtonColor = false,
            Font = Enum.Font.Arial,
            TextSize = 12,
            TextColor3 = COL.sub,
            Text = "",
        }, header)
        round(bind, 6)
        local track, setSwitch = makeSwitch(header)
        track.AnchorPoint = Vector2.new(1, 0.5)
        track.Position = UDim2.new(1, -14, 0.5, 0)
        local settings = mk("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            LayoutOrder = 1,
            Visible = false,
        }, frame)
        mk("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, settings)
        mk("UIPadding", { PaddingBottom = UDim.new(0, 6) }, settings)

        local card = {
            mod = mod, frame = frame, tag = tag, bind = bind, arrow = arrow, strip = header.strip, name = header.modName,
            settings = settings, setSwitch = setSwitch, built = false, expanded = false,
        }
        Menu.cards[#Menu.cards + 1] = card
        header.MouseButton1Click:Connect(function()
            toggle(mod)
            refreshCard(card)
        end)
        header.MouseButton2Click:Connect(function()
            setExpanded(card, not card.expanded)
        end)
        header.MouseEnter:Connect(function()
            frame.BackgroundColor3 = COL.cardHover
        end)
        header.MouseLeave:Connect(function()
            frame.BackgroundColor3 = COL.card
        end)
        bind.MouseButton1Click:Connect(function()
            local prev = Menu.listening
            Menu.listening = card
            if prev and prev ~= card then
                refreshCard(prev)
            end
            refreshCard(card)
        end)
    end
    showCategory(cats[1])
end

Menu.search = mk("TextBox", {
    AnchorPoint = Vector2.new(1, 0.5),
    Position = UDim2.new(1, -14, 0.5, 0),
    Size = UDim2.fromOffset(190, 24),
    BackgroundColor3 = COL.panel,
    BorderSizePixel = 0,
    ClearTextOnFocus = false,
    Font = Theme.font,
    TextSize = 14,
    TextColor3 = COL.text,
    PlaceholderText = "search",
    PlaceholderColor3 = COL.sub,
    TextXAlignment = Enum.TextXAlignment.Left,
    Text = "",
}, titleBar)
mk("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }, Menu.search)
mk("UIStroke", { Color = COL.stroke, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, Menu.search)

function Menu.applySearch()
    local q = Menu.search.Text:lower():gsub("%s", "")
    if q == "" then
        showCategory(Menu.category)
        return
    end
    for name, btn in pairs(Menu.catButtons) do
        btn.BackgroundColor3 = COL.panel
        btn.TextColor3 = COL.sub
    end
    for _, card in ipairs(Menu.cards) do
        card.frame.Visible = card.mod.name:lower():find(q, 1, true) ~= nil
    end
    content.CanvasPosition = Vector2.zero
    refreshAllCards()
end

Menu.searchConn = Menu.search:GetPropertyChangedSignal("Text"):Connect(function()
    Menu.applySearch()
end)

Menu.painted = {
    accent = Theme.red, hot = Theme.hot, bg = COL.bg, panel = COL.panel, card = COL.card,
    cardHover = COL.cardHover, stroke = COL.stroke, off = COL.off,
}
Menu.PROPS = {
    GuiObject = { "BackgroundColor3" },
    TextLabel = { "TextColor3" },
    TextButton = { "TextColor3" },
    TextBox = { "TextColor3", "PlaceholderColor3" },
    UIStroke = { "Color" },
    ScrollingFrame = { "ScrollBarImageColor3" },
    ImageLabel = { "ImageColor3" },
    ImageButton = { "ImageColor3" },
}
function Menu.retheme()
    local h, s = Theme.red:ToHSV()
    local k = min(1, s * 1.25)
    local new = {
        accent = Theme.red,
        hot = Theme.hot,
        bg = Color3.fromHSV(h, 0.17 * k, 0.047),
        panel = Color3.fromHSV(h, 0.28 * k, 0.071),
        card = Color3.fromHSV(h, 0.3 * k, 0.09),
        cardHover = Color3.fromHSV(h, 0.47 * k, 0.133),
        stroke = Color3.fromHSV(h, 0.89 * k, 0.275),
        off = Color3.fromHSV(h, 0.33 * k, 0.165),
    }
    local map, any = {}, false
    for key, c in pairs(new) do
        local old = Menu.painted[key]
        if old and old:ToHex() ~= c:ToHex() then
            map[old:ToHex()] = c
            any = true
        end
        COL[key] = c
    end
    Menu.painted = new
    if not any then
        return
    end
    for _, o in ipairs(menuGui:GetDescendants()) do
        for class, props in pairs(Menu.PROPS) do
            if o:IsA(class) then
                for _, p in ipairs(props) do
                    local c = map[o[p]:ToHex()]
                    if c then
                        o[p] = c
                    end
                end
            end
        end
    end
end
pcall(Menu.retheme)

Menu.CFG_DIR = "brutality/configs/"
if makefolder and isfolder then
    pcall(function()
        if not isfolder("brutality") then
            makefolder("brutality")
        end
        if not isfolder("brutality/configs") then
            makefolder("brutality/configs")
        end
    end)
end

Menu.cfgButton = mk("TextButton", {
    Size = UDim2.new(1, 0, 0, 32),
    BackgroundColor3 = COL.panel,
    BorderSizePixel = 0,
    AutoButtonColor = false,
    Font = Enum.Font.Arial,
    TextSize = 14,
    TextColor3 = COL.sub,
    Text = "Configs",
    LayoutOrder = 999,
}, sidebar)

Menu.cfgPanel = mk("Frame", {
    Position = content.Position,
    Size = content.Size,
    BackgroundTransparency = 1,
    Visible = false,
}, win)

Menu.cfgName = mk("TextBox", {
    Position = UDim2.fromOffset(0, 0),
    Size = UDim2.new(1, -96, 0, 30),
    BackgroundColor3 = COL.panel,
    BorderSizePixel = 0,
    ClearTextOnFocus = false,
    Font = Theme.font,
    TextSize = 14,
    TextColor3 = COL.text,
    PlaceholderText = "config name",
    PlaceholderColor3 = COL.sub,
    TextXAlignment = Enum.TextXAlignment.Left,
    Text = "",
}, Menu.cfgPanel)
mk("UIPadding", { PaddingLeft = UDim.new(0, 8) }, Menu.cfgName)
mk("UIStroke", { Color = COL.stroke, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, Menu.cfgName)

Menu.cfgSave = mk("TextButton", {
    AnchorPoint = Vector2.new(1, 0),
    Position = UDim2.new(1, -8, 0, 0),
    Size = UDim2.fromOffset(80, 30),
    BackgroundColor3 = Theme.red,
    BorderSizePixel = 0,
    AutoButtonColor = false,
    Font = Enum.Font.ArialBold,
    TextSize = 14,
    TextColor3 = Color3.new(1, 1, 1),
    Text = "save",
}, Menu.cfgPanel)

Menu.cfgStatus = mk("TextLabel", {
    Position = UDim2.fromOffset(2, 36),
    Size = UDim2.new(1, -10, 0, 18),
    BackgroundTransparency = 1,
    Font = Theme.font,
    TextSize = 13,
    TextColor3 = COL.sub,
    TextXAlignment = Enum.TextXAlignment.Left,
    Text = "",
}, Menu.cfgPanel)

Menu.cfgList = mk("ScrollingFrame", {
    Position = UDim2.fromOffset(0, 60),
    Size = UDim2.new(1, -8, 1, -60),
    BackgroundTransparency = 1,
    BorderSizePixel = 0,
    ScrollBarThickness = 3,
    ScrollBarImageColor3 = Theme.red,
    CanvasSize = UDim2.new(),
    AutomaticCanvasSize = Enum.AutomaticSize.Y,
}, Menu.cfgPanel)
mk("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.Name }, Menu.cfgList)

function Menu.cfgSay(text)
    Menu.cfgStatus.Text = text
end

function Menu.cfgClean(name)
    name = tostring(name or ""):gsub("[^%w%-_ ]", ""):gsub("^%s+", ""):gsub("%s+$", "")
    return name
end

function Menu.rebuildCards()
    for _, card in ipairs(Menu.cards) do
        if card.built then
            for _, c in ipairs(card.settings:GetChildren()) do
                if c:IsA("GuiObject") then
                    c:Destroy()
                end
            end
            card.built = false
            if card.expanded then
                buildSettings(card)
            end
        end
    end
    refreshAllCards()
end

function Menu.cfgRefresh()
    for _, c in ipairs(Menu.cfgList:GetChildren()) do
        if c:IsA("Frame") then
            c:Destroy()
        end
    end
    if not listfiles then
        Menu.cfgSay("executor has no listfiles")
        return
    end
    local ok, files = pcall(listfiles, "brutality/configs")
    if not ok or type(files) ~= "table" then
        return
    end
    for _, f in ipairs(files) do
        local name = f:gsub(string.char(92), "/"):match("([^/]+)%.json$")
        if name then
            local row = mk("Frame", {
                Name = name:lower(),
                Size = UDim2.new(1, 0, 0, 34),
                BackgroundColor3 = COL.card,
                BorderSizePixel = 0,
            }, Menu.cfgList)
            mk("TextLabel", {
                Position = UDim2.fromOffset(12, 0),
                Size = UDim2.new(1, -276, 1, 0),
                BackgroundTransparency = 1,
                Font = Theme.font,
                TextSize = 15,
                TextColor3 = COL.text,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
                Text = name,
            }, row)
            local path = Menu.CFG_DIR .. name .. ".json"
            local load = mk("TextButton", {
                AnchorPoint = Vector2.new(1, 0.5),
                Position = UDim2.new(1, -96, 0.5, 0),
                Size = UDim2.fromOffset(78, 24),
                BackgroundColor3 = COL.panel,
                BorderSizePixel = 0,
                AutoButtonColor = false,
                Font = Theme.font,
                TextSize = 13,
                TextColor3 = COL.text,
                Text = "load",
            }, row)
            local resave = mk("TextButton", {
                AnchorPoint = Vector2.new(1, 0.5),
                Position = UDim2.new(1, -182, 0.5, 0),
                Size = UDim2.fromOffset(78, 24),
                BackgroundColor3 = COL.panel,
                BorderSizePixel = 0,
                AutoButtonColor = false,
                Font = Theme.font,
                TextSize = 13,
                TextColor3 = Theme.red,
                Text = "save",
            }, row)
            resave.MouseButton1Click:Connect(function()
                local okS, err = pcall(saveConfig, path)
                if okS then
                    Menu.cfgName.Text = name
                    Menu.cfgSay("resaved " .. name)
                    resave.Text = "saved"
                    task.delay(1, function()
                        if resave.Parent then
                            resave.Text = "save"
                        end
                    end)
                else
                    Menu.cfgSay("save failed: " .. tostring(err))
                end
            end)
            local del = mk("TextButton", {
                AnchorPoint = Vector2.new(1, 0.5),
                Position = UDim2.new(1, -10, 0.5, 0),
                Size = UDim2.fromOffset(78, 24),
                BackgroundColor3 = COL.panel,
                BorderSizePixel = 0,
                AutoButtonColor = false,
                Font = Theme.font,
                TextSize = 13,
                TextColor3 = COL.sub,
                Text = "delete",
            }, row)
            load.MouseButton1Click:Connect(function()
                local okL, res = pcall(loadConfig, path, true)
                if okL and res then
                    Menu.cfgName.Text = name
                    Menu.rebuildCards()
                    hudDirty = true
                    configChanged()
                    Menu.cfgSay("loaded " .. name)
                else
                    Menu.cfgSay("could not load " .. name)
                end
            end)
            local armed = false
            del.MouseButton1Click:Connect(function()
                if not armed then
                    armed = true
                    del.Text = "sure?"
                    del.TextColor3 = Theme.hot
                    task.delay(2, function()
                        if del.Parent then
                            armed = false
                            del.Text = "delete"
                            del.TextColor3 = COL.sub
                        end
                    end)
                    return
                end
                if delfile and isfile(path) then
                    pcall(delfile, path)
                end
                Menu.cfgSay("deleted " .. name)
                Menu.cfgRefresh()
            end)
        end
    end
end

function Menu.showConfigs()
    if Menu.search.Text ~= "" then
        Menu.search.Text = ""
    end
    for _, btn in pairs(Menu.catButtons) do
        btn.BackgroundColor3 = COL.panel
        btn.TextColor3 = COL.sub
    end
    Menu.cfgButton.BackgroundColor3 = COL.card
    Menu.cfgButton.TextColor3 = COL.text
    Menu.cfgSave.BackgroundColor3 = Theme.red
    content.Visible = false
    Menu.cfgPanel.Visible = true
    Menu.cfgRefresh()
end

Menu.cfgButton.MouseButton1Click:Connect(Menu.showConfigs)
Menu.cfgSave.MouseButton1Click:Connect(function()
    local name = Menu.cfgClean(Menu.cfgName.Text)
    if name == "" then
        Menu.cfgSay("type a name first")
        return
    end
    Menu.cfgName.Text = name
    local ok, err = pcall(saveConfig, Menu.CFG_DIR .. name .. ".json")
    Menu.cfgSay(ok and ("saved " .. name) or ("save failed: " .. tostring(err)))
    Menu.cfgRefresh()
end)

local function setMenuOpen(on)
    Menu.open = on
    Menu.listening = nil
    Menu.dragSlider = nil
    menuGui.Enabled = on
    Menu.hudDrag = nil
    Menu.setBlur(on)
    if not on and Menu.handles then
        Menu.updateHandles()
    end
    if on then
        pcall(Menu.retheme)
        menuScale.Scale = clamp(camera.ViewportSize.Y / 1080, 0.8, 1.4)
        Menu.makeHandles()
        win.accentStrip.BackgroundColor3 = Theme.red
        titleBar.title.Text = string.format('<font color="#%s">%s</font> <font color="#8f8f8f">%s</font>', Theme.red:ToHex(), Theme.name, Theme.tag)
        refreshAllCards()
    end
end

local function finishBind(card, code)
    local mod = card.mod
    if code == Enum.KeyCode.Backspace or code == Enum.KeyCode.Delete then
        mod.key = nil
    elseif code ~= Enum.KeyCode.Escape and not RESERVED[code] then
        for _, other in ipairs(ModuleOrder) do
            if other ~= mod and other.key == code then
                other.key = nil
            end
        end
        mod.key = code
    end
    Menu.listening = nil
    rebuildKeyMap()
    refreshAllCards()
    configChanged()
end

local menuDragConn = UserInputService.InputChanged:Connect(function(input)
    local hd = Menu.hudDrag
    if hd and hd.ks and input.UserInputType == Enum.UserInputType.MouseMovement then
        local m = UserInputService:GetMouseLocation()
        local vp = camera.ViewportSize
        hd.ks.settings.x = clamp((hd.ox + m.X - hd.mx) / max(1, vp.X), 0, 1)
        hd.ks.settings.y = clamp((hd.oy + m.Y - hd.my) / max(1, vp.Y), 0, 1)
        return
    end
    if hd and input.UserInputType == Enum.UserInputType.MouseMovement then
        local ifs = Modules.Interface and Modules.Interface.settings
        if ifs then
            local m = UserInputService:GetMouseLocation()
            ifs[hd.key .. "X"] = floor(hd.ox + m.X - hd.mx)
            ifs[hd.key .. "Y"] = floor(hd.oy + m.Y - hd.my)
            hudDirty = true
        end
        return
    end
    local sl = Menu.dragSlider
    if sl and input.UserInputType == Enum.UserInputType.MouseMovement then
        sl.apply(input.Position.X, input.Position.Y)
    end
end)

local menuEndConn = UserInputService.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        Menu.dragSlider = nil
        if Menu.hudDrag then
            Menu.hudDrag = nil
            configChanged()
        end
    end
end)

local menuTickAcc = 0
local menuTickConn = RunService.Heartbeat:Connect(function(dt)
    if not Menu.open then
        return
    end
    Menu.updateHandles()
    menuTickAcc = menuTickAcc + dt
    if menuTickAcc >= 0.25 then
        menuTickAcc = 0
        refreshAllCards()
    end
end)

local inputConn = UserInputService.InputBegan:Connect(function(input, processed)
    if not alive then
        return
    end
    if input.UserInputType ~= Enum.UserInputType.Keyboard then
        return
    end
    local code = input.KeyCode
    if UserInputService:GetFocusedTextBox() then
        return
    end
    if Menu.listening then
        finishBind(Menu.listening, code)
        return
    end
    if code == MENU_KEY then
        setMenuOpen(not Menu.open)
        return
    end
    if Menu.open then
        if code == Enum.KeyCode.Escape then
            setMenuOpen(false)
        end
        return
    end
    if processed or UIState.any() then
        return
    end
    local mod = KeyMap[code]
    if mod then
        toggle(mod)
        return
    end
    if code == Enum.KeyCode.Insert then
        HUD.visible = not HUD.visible
        hudDirty = true
    elseif code == Enum.KeyCode.End then
        getgenv().ISREAL.unload()
    end
end)

local function unload()
    alive = false
    if Menu.blur then
        pcall(function()
            Menu.blur:Destroy()
        end)
        Menu.blur = nil
    end
    if hookState.aim2 == Aim then
        hookState.aim2 = nil
    end
    if hookState.scaffold == Scaffold then
        hookState.scaffold = nil
    end
    if hookState.antikbBase == AntiKB then
        hookState.antikbBase = nil
        hookState.antikb = nil
    end
    if hookState.animations == Animations then
        hookState.animations = nil
    end
    if hookState.glow == SwordGlow then
        hookState.glow = nil
    end
    if hookState.speed2 == Speed then
        hookState.speed2 = nil
    end
    for _, mod in ipairs(ModuleOrder) do
        if mod.enabled then
            setEnabled(mod, false)
        end
    end
    if frameConn then frameConn:Disconnect() end
    if hudConn then hudConn:Disconnect() end
    if inputConn then inputConn:Disconnect() end
    for _, c in ipairs({ menuDragConn, menuEndConn, menuTickConn, Menu.winDragMove, Menu.winDragEnd }) do
        c:Disconnect()
    end
    Menu.open = false
    if hookState.menu == Menu then
        hookState.menu = nil
    end
    pcall(function()
        menuGui:Destroy()
    end)
    for _, p in pairs(pools) do
        p:destroy()
    end
    pcall(function()
        local g = gui.Parent and gui.Parent:FindFirstChild("isreal_wallesp")
        if g then
            g:Destroy()
        end
    end)
    pcall(function()
        gui:Destroy()
    end)
    getgenv().ISREAL = nil
    getgenv().ISREAL_TOKEN = nil
end

getgenv().ISREAL = {
    version = VERSION,
    modules = Modules,
    order = ModuleOrder,
    world = World,
    aim = Aim,
    hud = {
        setSide = function(side)
            HUD.side = side == "right" and "right" or "left"
            hudDirty = true
        end,
        setScale = function(n)
            HUD.userScale = clamp(tonumber(n) or 1, 0.5, 3)
            hudDirty = true
        end,
        state = HUD,
    },
    unload = unload,
    loadConfig = function(path)
        local ok = loadConfig(path, true)
        if ok then
            pcall(Menu.rebuildCards)
            hudDirty = true
            configChanged()
        end
        return ok
    end,
    setEnabled = function(name, on)
        local mod = Modules[name]
        if mod then
            setEnabled(mod, on == true)
        end
        return mod and mod.enabled
    end,
    toggle = function(name)
        local mod = Modules[name]
        if mod then
            toggle(mod)
        end
        return mod and mod.enabled
    end,
    set = function(name, key, value)
        local mod = Modules[name]
        if mod and mod.settings then
            mod.settings[key] = value
            hudDirty = true
        end
    end,
}

local configLoaded = loadConfig()
refreshArraylist()
print(string.format("[Brutality] %s loaded | world %dx%dx%d @ %d,%d,%d | BLOCK=%s TPS=%d",
    VERSION, World.sx, World.sy, World.sz, World.ox, World.oy, World.oz, tostring(BLOCK), TPS))
print("[Brutality] RightShift menu | Insert hud | End unload | config " .. (configLoaded and "loaded" or "defaults"))
