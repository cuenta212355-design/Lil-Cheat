-- rs_roblox.lua | Lil Cheat - ESP + aimbot, executor script (needs Drawing API; mousemoverel optional)
-- INSERT = menu. everything off by default except ESP. re-executing unloads the old copy first.
-- w2s: Camera:WorldToViewportPoint (origin top-left, Y already screen-space)
-- ban risk: Byfron/Hyperion + per-game anticheats. use an alt account.

local env = (getgenv and getgenv()) or _G
if env.__RS_UNLOAD then pcall(env.__RS_UNLOAD) end

local Players   = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS       = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local Workspace = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MarketplaceService = game:GetService("MarketplaceService")
local GuiService = game:GetService("GuiService")
local LP        = Players.LocalPlayer
local Cam       = Workspace.CurrentCamera

assert(Drawing and Drawing.new, "executor has no Drawing API")

-- ------------------------------------------------------------ config
local PARTS = { "Head", "HumanoidRootPart", "Random" }
-- covers both R15 and R6 (and the hybrid rigs some games ship) so the random hitbox and
-- the stick-figure rig work regardless of which skeleton the game uses
local RANDOM_POOL = {
    "Head", "UpperTorso", "LowerTorso", "Torso",
    "LeftUpperArm", "LeftLowerArm", "LeftHand", "RightUpperArm", "RightLowerArm", "RightHand",
    "LeftUpperLeg", "LeftLowerLeg", "LeftFoot", "RightUpperLeg", "RightLowerLeg", "RightFoot",
    "Left Arm", "Right Arm", "Left Leg", "Right Leg",
}

local cfg = {
    -- esp
    esp = true, box = true, name = true, health = true, dist = true, tracers = false, skeleton = true,
    -- lighter-by-default: espRate/maxTargets/jointDots/boneGlow used to default to "everything, always",
    -- which is a lot of Drawing objects updating every frame in a packed lobby (box+outline+fill+full
    -- skeleton+glow outline+every joint dot+corners+headring, PER enemy) -- that's the main real cost
    -- behind "da mucho lag", not a bug so much as a too-heavy default. Still fully toggleable/adjustable,
    -- just not maxed out from the first load anymore.
    teamCheck = true, maxDist = 2000, classicColors = true, espRate = 30, maxTargets = 10,
    boxStyleIdx = 1, boneColorIdx = 1, jointDots = false, boneGlow = false, distFade = true, headScanner = true,
    offscreenArrows = true, radar = true, chamsFill = false, watermark = true,
    -- aimbot
    aim = false, aimHold = true, fov = 120, smooth = 0.30, partIdx = 1, visCheck = true, showFov = true,
    hitChance = 100, curveIdx = 1, aimKeyIdx = 1,
    predict = false, predictTime = 0.12,
    -- triggerbot
    trigger = false, triggerScope = true, triggerReact = 80, triggerFov = 6,
    -- rapid fire
    rapid = false, rapidCps = 12,
    autoSave = true, autoSkin = false, activeProfileIdx = 1,
    -- movement
    speedHack = false, speedVal = 16, jumpHack = false, jumpVal = 50, autoBhop = false,
    noclip = false, fly = false, flySpeed = 60,
}
local CURVES = { "Linear", "Ease out", "Ease in" } -- shapes the smoothing factor applied in aimAt()
local BOX_STYLES = { "Full", "Corners" } -- corner brackets are the modern "tactical" look
local BONE_COLORS = { "Solid", "Health", "Rainbow" } -- how the skeleton rig is colored
local CFG_FILE = "rs_roblox.json" -- legacy single-file path, still used as a fallback read on first load
local PROFILES = { "1", "2", "3" }
local function profilePath(n) return "rs_roblox_profile" .. tostring(n) .. ".json" end
local MENU_KEY = Enum.KeyCode.Insert
local AIM_KEYS = { "Right Mouse", "Left Mouse", "Left Shift", "Left Ctrl", "Mouse 3" }

local conns, objs, alive = {}, {}, true
local function conn(c) conns[#conns + 1] = c; return c end

-- ------------------------------------------------------------ game detection (gates the Skins tab to Rivals only)
-- RIVALS_PLACE_IDS is the real, confirmed fix for "I'm in Rivals and it says I'm not": the old version
-- relied on MarketplaceService:GetProductInfo / game.Name, and on your executor BOTH of those were
-- coming back empty/failing (game.Name in particular is unreliable in general -- Roblox doesn't
-- guarantee it holds the experience's display name, it's often just blank). Checking game.PlaceId needs
-- no API call at all, can't be throttled, and is instant -- it's the right primary check, not a fallback.
-- 17625359962 is Rivals' actual place id (confirmed). The name-based check stays as a secondary path in
-- case Rivals ever moves to a new place id, or a sub-place shares the universe.
local RIVALS_PLACE_IDS = { [17625359962] = true }
local gameState = { isRivals = RIVALS_PLACE_IDS[game.PlaceId] == true, checked = RIVALS_PLACE_IDS[game.PlaceId] == true }
local rivalsListeners = {}
local function onRivalsChange(fn) rivalsListeners[#rivalsListeners + 1] = fn end
local function setRivals(v)
    if gameState.checked and gameState.isRivals == v then return end
    gameState.isRivals = v; gameState.checked = true
    for _, fn in ipairs(rivalsListeners) do pcall(fn, v) end
end
local function readGameName()
    local ok, info = pcall(function() return MarketplaceService:GetProductInfo(game.PlaceId) end)
    if ok and info and info.Name and info.Name ~= "" then return info.Name end
    local ok2, nm = pcall(function() return game.Name end)
    if ok2 and nm and nm ~= "" then return nm end
    return nil
end
task.spawn(function()
    if RIVALS_PLACE_IDS[game.PlaceId] then return end -- already confirmed instantly above, no need to poll
    for attempt = 1, 6 do
        if not alive then return end
        local name = readGameName()
        if name then setRivals(name:lower():find("rivals", 1, true) ~= nil); break end
        task.wait(1.5)
    end
    -- keep rechecking afterward too -- covers the case where every early read failed/was blank, and
    -- the case of teleporting Rivals -> lobby -> Rivals again mid-session
    while alive do
        task.wait(8)
        local name = readGameName()
        if name then setRivals(name:lower():find("rivals", 1, true) ~= nil) end
    end
end)
local lockedPlr = nil -- current aimbot sticky target; ESP reads this to draw the lock indicator
local save, load -- forward-declared: defined near the Config page, called from every control's change handler

-- ------------------------------------------------------------ helpers
local function isTeammate(plr)
    return cfg.teamCheck and plr.Team ~= nil and plr.Team == LP.Team
end
local function charOf(plr)
    local c = plr.Character
    if not c then return end
    local hum = c:FindFirstChildOfClass("Humanoid")
    local root = c:FindFirstChild("HumanoidRootPart")
    if hum and root and hum.Health > 0 then return c, hum, root end
end
local function w2s(pos)
    local v, on = Cam:WorldToViewportPoint(pos)
    return Vector2.new(v.X, v.Y), on and v.Z > 0, v.Z
end
-- UserInputService:GetMouseLocation() is measured INCLUDING the Roblox top-bar inset, but
-- Camera:WorldToViewportPoint (and the Drawing library) are measured in viewport space, which
-- does NOT include that inset -- comparing the two directly without correcting for this is a
-- real, well-known ~36px offset bug that throws off FOV/trigger distance checks and makes the
-- aimbot (and the FOV ring's visual alignment) subtly wrong in every single game, not just Rivals.
local function mouseLoc()
    return UIS:GetMouseLocation() - GuiService:GetGuiInset()
end

-- ------------------------------------------------------------ movement
-- speed/jump are just Humanoid properties -- universal across every Roblox game, no game-specific hooks
-- needed. They're re-applied on every character spawn (CharacterAdded fires before most anticheats can
-- react) and every Heartbeat (covers a game script that tries to stomp them back to default).
local function applyMovementStats()
    if not (cfg.speedHack or cfg.jumpHack or cfg.autoBhop) then return end -- skip the Humanoid lookup entirely when nothing here is even on
    local hum = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
    if not hum then return end
    if cfg.speedHack then hum.WalkSpeed = cfg.speedVal end
    if cfg.jumpHack then hum.JumpPower = cfg.jumpVal; hum.UseJumpPower = true end
    -- auto bhop: the instant the Humanoid reports a grounded state, force it straight back into Jumping.
    -- re-triggers every frame you're touching ground, so holding a direction chains jumps automatically.
    if cfg.autoBhop and hum.FloorMaterial ~= Enum.Material.Air and hum:GetState() ~= Enum.HumanoidStateType.Jumping then
        hum:ChangeState(Enum.HumanoidStateType.Jumping)
    end
end
conn(LP.CharacterAdded:Connect(function(c)
    task.wait(0.1) -- let the Humanoid finish being created before touching it
    applyMovementStats()
end))

-- noclip: every BasePart in the character gets CanCollide turned off, every frame (so it also survives
-- the game re-enabling collision). Walking GetDescendants() on the whole character every single frame to
-- find them was real, avoidable cost -- a character's part list barely ever changes frame to frame, so
-- the full scan now only happens twice a second; the actual CanCollide stomp every frame just walks the
-- small cached list instead of re-touching the whole instance tree each time.
local noclipParts, noclipScanAcc = {}, 1 -- starts >= the interval so the first call scans immediately
local function applyNoclip(dt)
    local c = LP.Character
    if not c then noclipParts = {}; return end
    noclipScanAcc = noclipScanAcc + (dt or 0)
    if noclipScanAcc >= 0.5 then
        noclipScanAcc = 0
        local list = {}
        for _, part in ipairs(c:GetDescendants()) do
            if part:IsA("BasePart") then list[#list + 1] = part end
        end
        noclipParts = list
    end
    for _, part in ipairs(noclipParts) do
        if part.Parent and part.CanCollide then part.CanCollide = false end
    end
end

-- fly: holds the HumanoidRootPart's velocity to whatever direction is currently held (camera-relative
-- WASD + Space/Ctrl for up/down), bypassing the Humanoid's own walk physics entirely via a BodyVelocity.
-- gravity is defeated by the same BodyVelocity zeroing vertical fall every frame it's active.
local flyBV = nil
local flyKeys = { W = false, A = false, S = false, D = false, Space = false, Ctrl = false }
local function setupFly()
    local c, hum, root = charOf(LP)
    if not root then return end
    if flyBV then pcall(function() flyBV:Destroy() end) end
    flyBV = Instance.new("BodyVelocity")
    flyBV.MaxForce = Vector3.new(1e9, 1e9, 1e9)
    flyBV.Velocity = Vector3.new(0, 0, 0)
    flyBV.Parent = root
    if hum then hum.PlatformStand = false end
end
local function teardownFly()
    if flyBV then pcall(function() flyBV:Destroy() end); flyBV = nil end
end
conn(UIS.InputBegan:Connect(function(i, gp)
    if gp or not cfg.fly then return end
    if i.KeyCode == Enum.KeyCode.W then flyKeys.W = true
    elseif i.KeyCode == Enum.KeyCode.A then flyKeys.A = true
    elseif i.KeyCode == Enum.KeyCode.S then flyKeys.S = true
    elseif i.KeyCode == Enum.KeyCode.D then flyKeys.D = true
    elseif i.KeyCode == Enum.KeyCode.Space then flyKeys.Space = true
    elseif i.KeyCode == Enum.KeyCode.LeftControl then flyKeys.Ctrl = true end
end))
conn(UIS.InputEnded:Connect(function(i)
    if i.KeyCode == Enum.KeyCode.W then flyKeys.W = false
    elseif i.KeyCode == Enum.KeyCode.A then flyKeys.A = false
    elseif i.KeyCode == Enum.KeyCode.S then flyKeys.S = false
    elseif i.KeyCode == Enum.KeyCode.D then flyKeys.D = false
    elseif i.KeyCode == Enum.KeyCode.Space then flyKeys.Space = false
    elseif i.KeyCode == Enum.KeyCode.LeftControl then flyKeys.Ctrl = false end
end))
local function stepFly()
    if not flyBV then return end
    local camCf = Cam.CFrame
    local dir = Vector3.new(0, 0, 0)
    if flyKeys.W then dir = dir + camCf.LookVector end
    if flyKeys.S then dir = dir - camCf.LookVector end
    if flyKeys.D then dir = dir + camCf.RightVector end
    if flyKeys.A then dir = dir - camCf.RightVector end
    if flyKeys.Space then dir = dir + Vector3.new(0, 1, 0) end
    if flyKeys.Ctrl then dir = dir - Vector3.new(0, 1, 0) end
    if dir.Magnitude > 0 then dir = dir.Unit end
    flyBV.Velocity = dir * cfg.flySpeed
end
local wasFly, wasNoclip = false, false
local function stepMovement(dt)
    applyMovementStats()
    if cfg.fly and not wasFly then setupFly() end
    if not cfg.fly and wasFly then teardownFly() end
    wasFly = cfg.fly
    if cfg.fly then stepFly() end
    if cfg.noclip then
        applyNoclip(dt)
    elseif wasNoclip then
        local c = LP.Character -- just turned off -- restore collision on everything we were holding open
        if c then for _, p in ipairs(c:GetDescendants()) do if p:IsA("BasePart") then p.CanCollide = true end end end
        noclipParts = {}
    end
    wasNoclip = cfg.noclip
end

-- ------------------------------------------------------------ esp
local function newObj()
    local o = {
        fill    = Drawing.new("Square"), -- chams-style semi-transparent fill, created first so it renders under the box/outline
        box     = Drawing.new("Square"),
        outline = Drawing.new("Square"),
        name    = Drawing.new("Text"),
        hpBg    = Drawing.new("Line"),
        hp      = Drawing.new("Line"),
        tracer  = Drawing.new("Line"),
        headDot = Drawing.new("Circle"),
        headRing = Drawing.new("Circle"), -- outer pulsing "scanner" ring around the head dot
        lockBox = Drawing.new("Square"),
        arrow   = Drawing.new("Triangle"), -- off-screen direction indicator at the edge of the viewport
        radarDot = Drawing.new("Circle"),  -- this player's dot on the radar overlay
        bones   = {}, -- Line objects, built lazily per-character in renderEsp (the colored rig lines)
        boneGlow = {}, -- a darker, thicker copy drawn behind each bone line for an outlined/modern look
        joints  = {}, -- small filled circles at each distinct joint position
        corners = {}, -- 8 short Line segments used instead of a full box when boxStyleIdx == "Corners"
    }
    o.fill.Filled = true; o.fill.Thickness = 1
    o.box.Thickness = 1; o.box.Filled = false
    o.outline.Thickness = 3; o.outline.Filled = false; o.outline.Color = Color3.new(0.02, 0.02, 0.02)
    o.name.Size = 13; o.name.Center = true; o.name.Outline = true; o.name.Color = Color3.new(1, 1, 1)
    o.hpBg.Thickness = 4; o.hpBg.Color = Color3.new(0.02, 0.02, 0.02)
    o.hp.Thickness = 2
    o.tracer.Thickness = 1
    o.headDot.NumSides = 20; o.headDot.Thickness = 2; o.headDot.Filled = false; o.headDot.Color = Color3.fromRGB(40, 220, 90)
    o.headRing.NumSides = 24; o.headRing.Thickness = 1; o.headRing.Filled = false; o.headRing.Color = Color3.fromRGB(80, 160, 255)
    o.lockBox.Thickness = 2; o.lockBox.Filled = false; o.lockBox.Color = Color3.fromRGB(255, 220, 60)
    o.arrow.Filled = true; o.arrow.Thickness = 1
    o.radarDot.Filled = true; o.radarDot.NumSides = 8; o.radarDot.Thickness = 1
    -- Drawing objects default to Visible = true, so a just-joined player would flash a 0,0 box
    -- in the corner for one frame before the first renderEsp call; start everything hidden instead
    for k, d in pairs(o) do if d.Visible ~= nil then d.Visible = false end end
    return o
end
local function hide(o)
    for k, d in pairs(o) do if d.Visible ~= nil then d.Visible = false end end
    for _, l in ipairs(o.bones) do l.Visible = false end
    for _, l in ipairs(o.boneGlow) do l.Visible = false end
    for _, c in ipairs(o.joints) do c.Visible = false end
    for _, l in ipairs(o.corners) do l.Visible = false end
end
local function kill(o)
    for k, d in pairs(o) do if d.Visible ~= nil then pcall(function() d:Remove() end) end end
    for _, l in ipairs(o.bones) do pcall(function() l:Remove() end) end
    for _, l in ipairs(o.boneGlow) do pcall(function() l:Remove() end) end
    for _, c in ipairs(o.joints) do pcall(function() c:Remove() end) end
    for _, l in ipairs(o.corners) do pcall(function() l:Remove() end) end
end

-- simple stick-figure rig: head -> root, root -> each hand, root -> each foot.
-- works on R15 (named parts exist) and silently skips limbs an R6/custom rig doesn't have.
-- a real joint chain (head-torso-limb segments), not a star from the root — that's what was
-- making it look wrong. Falls back to R6's flat chain when the R15 parts aren't there.
local RIG_LINKS = {
    { "Head", "UpperTorso" }, { "UpperTorso", "LowerTorso" },                                   -- R15 spine
    { "UpperTorso", "LeftUpperArm" }, { "LeftUpperArm", "LeftLowerArm" }, { "LeftLowerArm", "LeftHand" },
    { "UpperTorso", "RightUpperArm" }, { "RightUpperArm", "RightLowerArm" }, { "RightLowerArm", "RightHand" },
    { "LowerTorso", "LeftUpperLeg" }, { "LeftUpperLeg", "LeftLowerLeg" }, { "LeftLowerLeg", "LeftFoot" },
    { "LowerTorso", "RightUpperLeg" }, { "RightUpperLeg", "RightLowerLeg" }, { "RightLowerLeg", "RightFoot" },
    { "Head", "Torso" },                                                                        -- R6 spine
    { "Torso", "Left Arm" }, { "Torso", "Right Arm" }, { "Torso", "Left Leg" }, { "Torso", "Right Leg" },
}
local function getBoneLines(o, n)
    while #o.bones < n do local l = Drawing.new("Line"); l.Thickness = 2; o.bones[#o.bones + 1] = l end
    return o.bones
end
local function getBoneGlow(o, n)
    while #o.boneGlow < n do local l = Drawing.new("Line"); l.Thickness = 4; l.Color = Color3.new(0.02, 0.02, 0.02); o.boneGlow[#o.boneGlow + 1] = l end
    return o.boneGlow
end
-- every distinct part name that appears in RIG_LINKS, in a stable order -- one joint dot per entry
local JOINT_PARTS = {}
do
    local seen = {}
    for _, link in ipairs(RIG_LINKS) do
        for _, name in ipairs(link) do
            if not seen[name] then seen[name] = true; JOINT_PARTS[#JOINT_PARTS + 1] = name end
        end
    end
end
local function getJointDots(o)
    while #o.joints < #JOINT_PARTS do
        local c = Drawing.new("Circle"); c.Filled = true; c.NumSides = 10; c.Color = Color3.fromRGB(40, 220, 90)
        o.joints[#o.joints + 1] = c
    end
    return o.joints
end
local function getCornerLines(o)
    while #o.corners < 8 do local l = Drawing.new("Line"); l.Thickness = 2; o.corners[#o.corners + 1] = l end
    return o.corners
end
-- a cheap continuous hue cycle, shared across every ESP'd player, so "Rainbow" bone color sweeps in sync
local function rainbowColor(now, offset)
    return Color3.fromHSV(((now * 0.15) + (offset or 0)) % 1, 0.85, 1)
end

local function addPlayer(plr)
    if plr == LP or objs[plr] then return end
    objs[plr] = newObj()
end
local function removePlayer(plr)
    if objs[plr] then kill(objs[plr]); objs[plr] = nil end
end

local function renderEsp(plr, o)
    if not cfg.esp then return hide(o) end
    local c, hum, root = charOf(plr)
    if not c or isTeammate(plr) then return hide(o) end
    local dist = (Cam.CFrame.Position - root.Position).Magnitude
    if dist > cfg.maxDist then return hide(o) end
    local top, onTop = w2s(root.Position + Vector3.new(0, 3, 0))
    local bot, onBot = w2s(root.Position - Vector3.new(0, 3.2, 0))
    if not (onTop or onBot) then return hide(o) end

    local now = os.clock()
    local h = math.abs(bot.Y - top.Y)
    local w = h / 1.8
    local x, y = top.X - w / 2, top.Y
    local col = cfg.classicColors and Color3.fromRGB(255, 20, 20) or (plr.Team and plr.TeamColor.Color) or Color3.fromRGB(255, 60, 60)

    -- distance fade: further targets draw thinner/dimmer instead of popping at full strength same as someone right next to you
    local fadeT = cfg.distFade and math.clamp(dist / cfg.maxDist, 0, 1) * 0.6 or 0

    local useCorners = BOX_STYLES[cfg.boxStyleIdx] == "Corners"
    o.box.Visible = cfg.box and not useCorners; o.outline.Visible = cfg.box and not useCorners
    if o.box.Visible then
        o.box.Position = Vector2.new(x, y); o.box.Size = Vector2.new(w, h); o.box.Color = col
        o.box.Transparency = 1 - fadeT
        o.outline.Position = o.box.Position; o.outline.Size = o.box.Size
        o.outline.Transparency = 1 - fadeT
    end
    -- chams-style fill: a mostly-transparent flood of color inside the box, under the crisp outline
    o.fill.Visible = cfg.box and cfg.chamsFill
    if o.fill.Visible then
        o.fill.Position = Vector2.new(x, y); o.fill.Size = Vector2.new(w, h)
        o.fill.Color = col; o.fill.Transparency = 0.82 + fadeT * 0.1
    end
    -- "Corners" style: 8 short brackets at each corner instead of a full box outline -- the modern/tactical look
    local corners = getCornerLines(o)
    if cfg.box and useCorners then
        local cl = math.min(w, h) * 0.28
        local pts = {
            { Vector2.new(x, y), Vector2.new(x + cl, y) }, { Vector2.new(x, y), Vector2.new(x, y + cl) },
            { Vector2.new(x + w, y), Vector2.new(x + w - cl, y) }, { Vector2.new(x + w, y), Vector2.new(x + w, y + cl) },
            { Vector2.new(x, y + h), Vector2.new(x + cl, y + h) }, { Vector2.new(x, y + h), Vector2.new(x, y + h - cl) },
            { Vector2.new(x + w, y + h), Vector2.new(x + w - cl, y + h) }, { Vector2.new(x + w, y + h), Vector2.new(x + w, y + h - cl) },
        }
        for i, seg in ipairs(pts) do
            corners[i].Visible = true; corners[i].From = seg[1]; corners[i].To = seg[2]
            corners[i].Color = col; corners[i].Transparency = 1 - fadeT
        end
    else
        for _, l in ipairs(corners) do l.Visible = false end
    end

    o.name.Visible = cfg.name or cfg.dist
    local label = (cfg.name and plr.DisplayName or "") .. ((cfg.name and cfg.dist) and " " or "") ..
                  (cfg.dist and ("[" .. math.floor(dist) .. "]") or "")
    o.name.Text = label
    o.name.Position = Vector2.new(top.X, y - 16)

    local frac = math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
    o.hpBg.Visible = cfg.health; o.hp.Visible = cfg.health
    o.hpBg.From = Vector2.new(x - 5, y + h); o.hpBg.To = Vector2.new(x - 5, y)
    o.hp.From = Vector2.new(x - 5, y + h); o.hp.To = Vector2.new(x - 5, y + h - h * frac)
    o.hp.Color = Color3.fromRGB(255 * (1 - frac), 255 * frac, 20)

    o.tracer.Visible = cfg.tracers
    o.tracer.From = Vector2.new(Cam.ViewportSize.X / 2, Cam.ViewportSize.Y)
    o.tracer.To = Vector2.new(top.X, bot.Y); o.tracer.Color = col

    -- yellow outline on whoever the aimbot is currently locked onto
    o.lockBox.Visible = cfg.aim and lockedPlr == plr
    if o.lockBox.Visible then o.lockBox.Position = Vector2.new(x - 3, y - 3); o.lockBox.Size = Vector2.new(w + 6, h + 6) end

    -- stick-figure rig + head dot, over the box -- bail out early when skeleton is off so we skip every
    -- FindFirstChild/WorldToViewportPoint call below (this is the heaviest part of ESP per player)
    if not cfg.skeleton then
        o.headDot.Visible = false; o.headRing.Visible = false
        local bones = getBoneLines(o, #RIG_LINKS)
        for i = 1, #RIG_LINKS do bones[i].Visible = false end
        local glow = getBoneGlow(o, #RIG_LINKS)
        for i = 1, #RIG_LINKS do glow[i].Visible = false end
        for _, dot in ipairs(getJointDots(o)) do dot.Visible = false end
        return
    end

    local mode = BONE_COLORS[cfg.boneColorIdx]
    local skelCol
    if mode == "Health" then
        local frac2 = math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
        skelCol = Color3.fromRGB(255 * (1 - frac2), 255 * frac2, 40)
    elseif mode == "Rainbow" then
        skelCol = rainbowColor(now, (plr.UserId % 10) * 0.1)
    else
        skelCol = Color3.fromRGB(40, 220, 90)
    end

    local headPart = c:FindFirstChild("Head")
    o.headDot.Visible = headPart ~= nil
    o.headRing.Visible = false
    if o.headDot.Visible then
        local hs, hon = w2s(headPart.Position)
        o.headDot.Visible = hon
        if hon then
            o.headDot.Position = hs; o.headDot.Radius = w * 0.35; o.headDot.Color = skelCol
            o.headDot.Transparency = 1 - fadeT
            -- pulsing scanner ring around the head, breathing radius+fade on a sine -- a cheap per-frame
            -- calc (no tween object needed since Drawing isn't tweenable), reads as "actively tracked"
            if cfg.headScanner then
                o.headRing.Visible = true
                local pulse = (math.sin(now * 2.4 + (plr.UserId % 7)) + 1) / 2 -- 0..1
                o.headRing.Position = hs; o.headRing.Radius = w * 0.35 + 3 + pulse * 4
                o.headRing.Color = Color3.fromRGB(80, 160, 255)
                o.headRing.Transparency = (1 - fadeT) * (0.25 + pulse * 0.5)
            end
        end
    end

    -- glow pool is created first so its Drawing objects sit underneath the main colored lines created
    -- just after (Drawing renders later-created objects on top of earlier ones)
    local glow = getBoneGlow(o, #RIG_LINKS)
    local bones = getBoneLines(o, #RIG_LINKS)
    for i, link in ipairs(RIG_LINKS) do
        local l, g = bones[i], glow[i]
        local p1, p2 = c:FindFirstChild(link[1]), c:FindFirstChild(link[2])
        if p1 and p2 then
            local s1, on1 = w2s(p1.Position); local s2, on2 = w2s(p2.Position)
            if on1 and on2 then
                l.Visible = true; l.From = s1; l.To = s2; l.Color = skelCol; l.Transparency = 1 - fadeT
                -- dark outline line drawn first (thicker, underneath) so the colored line reads crisp
                -- against any background -- the "outlined/modern" look instead of a flat single stroke
                g.Visible = cfg.boneGlow; g.From = s1; g.To = s2; g.Transparency = 1 - fadeT
            else l.Visible = false; g.Visible = false end
        else l.Visible = false; g.Visible = false end
    end

    if cfg.jointDots then
        local joints = getJointDots(o)
        for i, partName in ipairs(JOINT_PARTS) do
            local dot = joints[i]
            local p = c:FindFirstChild(partName)
            if p then
                local s, on = w2s(p.Position)
                if on then
                    dot.Visible = true; dot.Position = s; dot.Radius = 2.3; dot.Color = skelCol; dot.Transparency = 1 - fadeT
                else dot.Visible = false end
            else dot.Visible = false end
        end
    else
        for _, dot in ipairs(getJointDots(o)) do dot.Visible = false end
    end
end

-- ------------------------------------------------------------ off-screen arrows + radar
-- off-screen arrows reuse the same throttled candidate list the ESP loop builds (see the main
-- RenderStepped connection below) so this costs nothing extra on top of what ESP already computes
local function renderOffscreenArrows(candidates)
    if not cfg.offscreenArrows then
        for _, o in pairs(objs) do o.arrow.Visible = false end
        return
    end
    local vp = Cam.ViewportSize
    local center = vp / 2
    local margin = 44
    local maxX, maxY = math.max(center.X - margin, 10), math.max(center.Y - margin, 10)
    local seen = {}
    for _, cdt in ipairs(candidates) do
        seen[cdt.plr] = true
        local o = cdt.o
        local screenPos, onScreen = w2s(cdt.root.Position)
        local onRect = onScreen and screenPos.X >= 0 and screenPos.X <= vp.X and screenPos.Y >= 0 and screenPos.Y <= vp.Y
        if onRect then
            o.arrow.Visible = false
        else
            local toTarget = cdt.root.Position - Cam.CFrame.Position
            local flat = Vector2.new(Cam.CFrame.RightVector:Dot(toTarget), -Cam.CFrame.UpVector:Dot(toTarget))
            local len = flat.Magnitude
            local dir = (len > 0.001) and Vector2.new(flat.X / len, flat.Y / len) or Vector2.new(0, -1)
            local scale = math.min(maxX / math.max(math.abs(dir.X), 1e-4), maxY / math.max(math.abs(dir.Y), 1e-4))
            local tip = center + dir * scale
            local perp = Vector2.new(-dir.Y, dir.X)
            o.arrow.Visible = true
            o.arrow.PointA = tip
            o.arrow.PointB = tip - dir * 14 + perp * 7
            o.arrow.PointC = tip - dir * 14 - perp * 7
            o.arrow.Color = cfg.classicColors and Color3.fromRGB(255, 20, 20) or Color3.fromRGB(255, 60, 60)
        end
    end
    for plr, o in pairs(objs) do if not seen[plr] then o.arrow.Visible = false end end
end

-- fixed radar overlay, bottom-left of the screen, heading-locked (your facing direction is always "up")
-- so you can read it at a glance without translating world directions in your head
local RADAR_RADIUS = 65
local radarBg = Drawing.new("Circle")
radarBg.Filled = true; radarBg.NumSides = 48; radarBg.Color = Color3.fromRGB(8, 9, 13); radarBg.Transparency = 0.45
local radarBorder = Drawing.new("Circle")
radarBorder.Filled = false; radarBorder.NumSides = 48; radarBorder.Thickness = 1.5; radarBorder.Color = Color3.fromRGB(80, 160, 255)
local radarFwd = Drawing.new("Line")
radarFwd.Thickness = 2; radarFwd.Color = Color3.fromRGB(80, 160, 255)
local radarCenterDot = Drawing.new("Circle")
radarCenterDot.Filled = true; radarCenterDot.NumSides = 8; radarCenterDot.Radius = 3; radarCenterDot.Color = Color3.new(1, 1, 1)

-- small top-left watermark HUD: live FPS, how many players ESP is currently tracking, and the Rivals
-- skins-tab state, so there's always an at-a-glance readout even with the menu closed
local watermark = Drawing.new("Text")
watermark.Size = 14; watermark.Font = 2; watermark.Color = Color3.fromRGB(80, 160, 255); watermark.Outline = true
watermark.Position = Vector2.new(10, 10)
local fpsSamples = {}
local function renderWatermark(targetCount)
    watermark.Visible = cfg.watermark
    if not cfg.watermark then return end
    local avgFps = 0
    for _, f in ipairs(fpsSamples) do avgFps = avgFps + f end
    avgFps = (#fpsSamples > 0) and math.floor(avgFps / #fpsSamples) or 0
    local tag = gameState.isRivals and "Rivals" or "—"
    watermark.Text = string.format("Lil Cheat | %d fps | %d target%s | %s", avgFps, targetCount, targetCount == 1 and "" or "s", tag)
end

local function renderRadar(candidates)
    local on = cfg.radar
    radarBg.Visible = on; radarBorder.Visible = on; radarFwd.Visible = on; radarCenterDot.Visible = on
    if not on then
        for _, o in pairs(objs) do o.radarDot.Visible = false end
        return
    end
    local vp = Cam.ViewportSize
    local center = Vector2.new(RADAR_RADIUS + 20, vp.Y - RADAR_RADIUS - 20)
    radarBg.Position = center; radarBg.Radius = RADAR_RADIUS
    radarBorder.Position = center; radarBorder.Radius = RADAR_RADIUS
    radarCenterDot.Position = center
    radarFwd.From = center; radarFwd.To = center + Vector2.new(0, -RADAR_RADIUS + 6)

    local look = Cam.CFrame.LookVector
    local yaw = math.atan2(look.X, look.Z)
    local cosY, sinY = math.cos(-yaw), math.sin(-yaw)
    local lpChar = LP.Character
    local lpRoot = lpChar and lpChar:FindFirstChild("HumanoidRootPart")
    local origin = (lpRoot and lpRoot.Position) or Cam.CFrame.Position
    local scale = RADAR_RADIUS / math.max(cfg.maxDist, 1)

    local seen = {}
    for _, cdt in ipairs(candidates) do
        seen[cdt.plr] = true
        local o = cdt.o
        local rel = cdt.root.Position - origin
        local rx = rel.X * cosY - rel.Z * sinY
        local rz = rel.X * sinY + rel.Z * cosY
        local off = Vector2.new(rx, rz) * scale
        local len = off.Magnitude
        if len > RADAR_RADIUS - 3 then off = off * ((RADAR_RADIUS - 3) / math.max(len, 0.001)) end
        o.radarDot.Visible = true
        o.radarDot.Position = center + Vector2.new(off.X, -off.Y)
        o.radarDot.Radius = 3
        o.radarDot.Color = cfg.classicColors and Color3.fromRGB(255, 20, 20) or Color3.fromRGB(255, 60, 60)
    end
    for plr, o in pairs(objs) do if not seen[plr] then o.radarDot.Visible = false end end
end

-- ------------------------------------------------------------ aimbot
local fovCircle = Drawing.new("Circle")
fovCircle.NumSides = 64; fovCircle.Thickness = 1; fovCircle.Color = Color3.new(1, 1, 1); fovCircle.Filled = false

-- real, confirmed Rivals path (not a guess): the live weapon viewmodels sit in a "Weapons" folder
-- under the LocalPlayer's own PlayerScripts.Assets.ViewModels. Used below so the visibility raycast
-- ignores your OWN first-person gun/arms -- without this, your own viewmodel sitting right in front of
-- the camera could block the ray and make a perfectly visible enemy register as "not visible", which
-- looks exactly like "the aimbot randomly refuses to lock."
local function getViewmodelsRoot()
    local ok, ps = pcall(function() return LP:FindFirstChild("PlayerScripts") end)
    if not (ok and ps) then return nil end
    local assets = ps:FindFirstChild("Assets")
    if not assets then return nil end
    return assets:FindFirstChild("ViewModels")
end

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude

local function visible(targetPart, targetChar)
    local filter = { LP.Character, Cam }
    local vmRoot = getViewmodelsRoot()
    if vmRoot then filter[#filter + 1] = vmRoot end
    rayParams.FilterDescendantsInstances = filter
    local origin = Cam.CFrame.Position
    local hit = Workspace:Raycast(origin, targetPart.Position - origin, rayParams)
    return hit == nil or hit.Instance:IsDescendantOf(targetChar)
end

local function aimHeld()
    if not cfg.aimHold then return true end
    local choice = AIM_KEYS[cfg.aimKeyIdx]
    if choice == "Right Mouse" then return UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
    elseif choice == "Left Mouse" then return UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
    elseif choice == "Mouse 3" then return UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton3)
    elseif choice == "Left Shift" then return UIS:IsKeyDown(Enum.KeyCode.LeftShift)
    elseif choice == "Left Ctrl" then return UIS:IsKeyDown(Enum.KeyCode.LeftControl)
    end
    return false
end

-- velocity-led aim: predicts where a moving target will be `predictTime` seconds from now,
-- using their root part's current velocity, instead of always aiming at where they are right now.
local function getVelocity(part)
    local root = part.Parent and part.Parent:FindFirstChild("HumanoidRootPart")
    local ok, v = pcall(function() return root and root.AssemblyLinearVelocity end)
    return (ok and v) or Vector3.new()
end
local function predictedPos(part)
    if not cfg.predict then return part.Position end
    return part.Position + getVelocity(part) * cfg.predictTime
end

-- resolves cfg.partIdx (Head / HumanoidRootPart / Random) to an actual part on a character.
-- "Random" re-rolls on every call, so during a hold it can jump target point shot to shot.
-- FIX: "Random" used to re-roll a new limb on every single call (several times per frame), so the
-- aim point teleported between head/hands/feet constantly -- that's the "se buguea todo" jitter.
-- Now it picks one random part per character and sticks to it for that character's whole life
-- (weak-keyed so it cleans itself up on respawn/death instead of leaking memory).
-- FIX 2: the cache used to store whatever it picked even when the limb pool came back EMPTY (character
-- still streaming/loading in, so FindFirstChild found nothing yet) -- in that case it fell back to
-- HumanoidRootPart and then cached THAT forever for the character's whole life, since HumanoidRootPart
-- stays validly parented the entire time. That's what "Random no funciona" actually was: on plenty of
-- targets it silently degraded into "always root part" and never became a real random limb. Now a miss
-- is only ever a one-frame fallback -- it keeps retrying every call until the pool actually has limbs in
-- it, and only caches once it picked a real one.
local randomPick = setmetatable({}, { __mode = "k" })
local function resolvePart(c)
    local sel = PARTS[cfg.partIdx]
    if sel == "Random" then
        local picked = randomPick[c]
        if not picked or not picked.Parent then
            local pool = {}
            for _, n in ipairs(RANDOM_POOL) do local p = c:FindFirstChild(n); if p then pool[#pool + 1] = p end end
            if #pool > 0 then
                picked = pool[math.random(1, #pool)]
                randomPick[c] = picked
            else
                picked = c:FindFirstChild("HumanoidRootPart") -- not cached -- retry for real limbs next call
            end
        end
        return picked
    end
    return c:FindFirstChild(sel) or c:FindFirstChild("HumanoidRootPart")
end

-- sticky target: once locked, keep following the same player (re-resolving their current
-- part every frame) instead of jumping to whichever player is nearest the crosshair this
-- instant — that jumpiness was making the aim look twitchy. Drops the lock once the player
-- leaves FOV, dies, or goes invisible.
-- how far (in studs) a target can be and still be picked/kept by the aimbot -- without this, getTarget
-- only ever checked screen-space pixel distance, so it could lock onto something tiny and extremely far
-- away just because it happened to render near the crosshair, which reads as "the aimbot is locking onto
-- nothing/failing" since you can't see or hit something that far off. Capped to the same cfg.maxDist ESP
-- already uses, which is the distance the person can actually expect to be relevant.
local function worldDist(pos)
    return (Cam.CFrame.Position - pos).Magnitude
end

local function getTarget()
    local mouse = mouseLoc()

    if lockedPlr then
        if lockedPlr.Parent and not isTeammate(lockedPlr) then
            local c = charOf(lockedPlr)
            local part = c and resolvePart(c)
            if part and worldDist(part.Position) <= cfg.maxDist then
                local sp, on = w2s(part.Position)
                if on and (sp - mouse).Magnitude <= cfg.fov * 1.4 and (not cfg.visCheck or visible(part, c)) then
                    return part
                end
            end
        end
        lockedPlr = nil
    end

    local best, bestD, bestPlr
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LP and not isTeammate(plr) then
            local c = charOf(plr)
            local part = c and resolvePart(c)
            if part and worldDist(part.Position) <= cfg.maxDist then
                local sp, on = w2s(part.Position)
                if on then
                    local d = (sp - mouse).Magnitude
                    if d <= cfg.fov and (not bestD or d < bestD) and (not cfg.visCheck or visible(part, c)) then
                        best, bestD, bestPlr = part, d, plr
                    end
                end
            end
        end
    end
    lockedPlr = bestPlr
    return best
end

-- curve shapes the raw smoothing factor: Linear leaves it alone, Ease out moves fast then
-- settles (snappier lock), Ease in starts slow and accelerates (more human-looking).
local function curveShape(t)
    local shape = CURVES[cfg.curveIdx]
    if shape == "Ease out" then return 1 - (1 - t) ^ 2
    elseif shape == "Ease in" then return t ^ 2
    else return t end
end

-- fallback path for executors without mousemoverel: setting Cam.CFrame directly from the same
-- RenderStepped connection as everything else is a coin flip in most games, because a lot of games
-- (this includes Rivals) run their OWN camera controller on RenderStepped too, and whichever of the
-- two runs second each frame wins -- that fight is exactly what "aimbot barely moves the camera" or
-- "it jitters and fights itself" looks like, in any game with a custom camera script, not just this one.
-- Fix: apply the camera-based fallback from a dedicated RunService:BindToRenderStep callback at a
-- priority just after Enum.RenderPriority.Camera, so it always runs AFTER the game's own camera update
-- that frame and actually sticks, regardless of which game this is loaded into.
local pendingAimCFrame, pendingAimFactor = nil, nil
-- BindToRenderStep throws if a callback under this name is already bound -- which happens the instant
-- the script gets re-executed without rejoining and the PREVIOUS copy's unload() didn't get to run this
-- far (see the pcall hardening in unload() above). That throw used to be unguarded and top-level, which
-- silently killed every line of setup after it on that re-run -- menu, main loop, everything -- while
-- whatever had already built (the early ESP objects) kept sitting there doing nothing. Force-unbind any
-- stale one first so this can never again take the rest of the script down with it.
pcall(function() RunService:UnbindFromRenderStep("RSLilCheatAimCam") end)
pcall(function()
    RunService:BindToRenderStep("RSLilCheatAimCam", Enum.RenderPriority.Camera.Value + 1, function()
        if pendingAimCFrame then
            local ok = pcall(function() Cam.CFrame = Cam.CFrame:Lerp(pendingAimCFrame, pendingAimFactor) end)
            if not ok then pendingAimCFrame = nil end
            pendingAimCFrame = nil
        end
    end)
end)

-- frame-rate independent: without the dt correction, smoothing felt different (snappier)
-- at 144fps than at 60fps for the same slider value, since mousemoverel ran more often.
local function aimAt(part, dt)
    if cfg.hitChance < 100 and math.random(1, 100) > cfg.hitChance then return end -- intentional miss chance
    local shaped = curveShape(math.clamp(cfg.smooth, 0.02, 1))
    local factor = 1 - (1 - shaped) ^ (dt * 60) -- normalized to a 60fps baseline
    local aimPos = predictedPos(part)
    if mousemoverel then -- works in shiftlock / first person too, and needs no camera-order trick at all
        local sp = w2s(aimPos)
        local m = mouseLoc()
        mousemoverel((sp.X - m.X) * factor, (sp.Y - m.Y) * factor)
    else
        pendingAimCFrame = CFrame.new(Cam.CFrame.Position, aimPos)
        pendingAimFactor = factor
    end
end

-- triggerbot: fires when an enemy is under the crosshair (small screen-space radius), independent
-- of the aimbot. reaction time is a deliberate delay so every "lock" isn't an instant click.
local triggerQueued = false
local triggerScanAcc = 0
local function doTriggerBot(dt)
    if not cfg.trigger then return end
    if cfg.triggerScope and not aimHeld() then return end
    if not (mouse1click or (mouse1press and mouse1release)) then return end
    if triggerQueued then return end
    -- same reasoning as the aimbot's target scan above: this loops every player and can raycast several
    -- of them every call -- 30 scans a second is still effectively instant reaction time once
    -- cfg.triggerReact's own delay is added on top, and it's a lot cheaper than scanning 100+ times/sec
    triggerScanAcc = triggerScanAcc + (dt or 1 / 30)
    if triggerScanAcc < 1 / 30 then return end
    triggerScanAcc = 0
    local center = Cam.ViewportSize / 2
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LP and not isTeammate(plr) then
            local c = charOf(plr)
            local part = c and (c:FindFirstChild("Head") or c:FindFirstChild("HumanoidRootPart"))
            if part then
                local sp, on = w2s(part.Position)
                if on and (sp - center).Magnitude <= cfg.triggerFov and (not cfg.visCheck or visible(part, c)) then
                    triggerQueued = true
                    task.delay(cfg.triggerReact / 1000, function()
                        if mouse1click then pcall(mouse1click)
                        else pcall(mouse1press); task.delay(0.02, function() pcall(mouse1release) end) end
                        triggerQueued = false
                    end)
                    return
                end
            end
        end
    end
end

-- rapid fire: auto-clicks at cfg.rapidCps while aim is held. no-op if the executor can't send clicks.
local rapidAcc = 0
local function doRapidFire(dt)
    if not (cfg.rapid and cfg.aim and aimHeld()) then return end
    if not (mouse1click or (mouse1press and mouse1release)) then return end
    rapidAcc = rapidAcc + dt
    local interval = 1 / math.max(cfg.rapidCps, 1)
    while rapidAcc >= interval do
        rapidAcc = rapidAcc - interval
        if mouse1click then mouse1click()
        else mouse1press(); task.delay(0.02, function() pcall(mouse1release) end) end
    end
end

-- ------------------------------------------------------------ loop
for _, p in ipairs(Players:GetPlayers()) do addPlayer(p) end
conn(Players.PlayerAdded:Connect(addPlayer))
conn(Players.PlayerRemoving:Connect(removePlayer))

local lastT = os.clock()
local espAcc = 0
local aimAcc, cachedAimPart = 0, nil
conn(RunService.RenderStepped:Connect(function()
    if not alive then return end
    local now = os.clock(); local dt = now - lastT; lastT = now
    Cam = Workspace.CurrentCamera

    -- ESP drawing is the heaviest part of this script (WorldToViewportPoint per bone, per player, every frame).
    -- Throttling it to cfg.espRate Hz, and only drawing the closest cfg.maxTargets, keeps the look full while
    -- capping the cost when a server is packed with players -- aim/trigger/rapid-fire stay full framerate below.
    espAcc = espAcc + dt
    local tick = cfg.espRate > 0 and (1 / cfg.espRate) or 0
    if espAcc >= tick then
        espAcc = 0
        -- built once per tick and shared by ESP, the off-screen arrows and the radar -- none of those
        -- three cost anything extra over just building this list, so it's gated by maxDist/teammate
        -- only, not by cfg.esp, since arrows/radar are meant to work even with boxes/skeleton off
        local candidates = {}
        for plr, o in pairs(objs) do
            local c = charOf(plr)
            local root = c and c:FindFirstChild("HumanoidRootPart")
            if root and not isTeammate(plr) then
                local d = (Cam.CFrame.Position - root.Position).Magnitude
                if d <= cfg.maxDist then candidates[#candidates + 1] = { plr = plr, o = o, d = d, root = root } end
            end
        end
        table.sort(candidates, function(a, b) return a.d < b.d end)

        if cfg.esp then
            local limit = (cfg.maxTargets > 0) and math.min(cfg.maxTargets, #candidates) or #candidates
            local shown = {}
            for i = 1, limit do shown[candidates[i].plr] = true end
            for plr, o in pairs(objs) do
                if shown[plr] then
                    local ok = pcall(renderEsp, plr, o)
                    if not ok then hide(o) end
                else
                    hide(o)
                end
            end
        else
            for _, o in pairs(objs) do hide(o) end
        end

        pcall(renderOffscreenArrows, candidates)
        pcall(renderRadar, candidates)
        pcall(renderWatermark, #candidates)
    end

    -- rolling FPS average over the last ~30 samples, sampled every frame regardless of the ESP throttle
    -- so the watermark's number stays smooth and current even while espRate is turned down
    fpsSamples[#fpsSamples + 1] = (dt > 0) and (1 / dt) or 0
    if #fpsSamples > 30 then table.remove(fpsSamples, 1) end

    pcall(stepMovement, dt)
    fovCircle.Visible = cfg.aim and cfg.showFov
    if cfg.aim then
        fovCircle.Position = mouseLoc(); fovCircle.Radius = cfg.fov
        -- gentle thickness breathing on the FOV ring -- a cheap sine, no tween object needed since
        -- Drawing isn't tweenable, just gives the circle a pulse like the reference's "visualize" ring
        fovCircle.Thickness = 1 + math.sin(now * 2.2) * 0.5 + 0.5
        -- ACCENT isn't declared yet at this point in the file (the UI section comes later), so the
        -- accent color is hardcoded here to match it rather than referencing the not-yet-local upvalue
        fovCircle.Color = aimHeld() and Color3.fromRGB(80, 160, 255) or Color3.new(1, 1, 1)
        if aimHeld() then
            -- getTarget() loops every player on the server AND raycasts the closest few for visibility --
            -- that used to run on EVERY single rendered frame (so 100+ times a second at high fps), which
            -- is real, measurable cost on a full server. Re-picking WHICH player/part to aim at 30 times a
            -- second is still instant to a human; the actual aim MOVEMENT (aimAt) still runs every frame
            -- off the live part reference below, so smoothness doesn't suffer at all -- only the expensive
            -- re-scan does.
            aimAcc = aimAcc + dt
            if aimAcc >= 1 / 30 then
                aimAcc = 0
                local okT, t = pcall(getTarget)
                cachedAimPart = okT and t or nil
            end
            if cachedAimPart and cachedAimPart.Parent then
                pcall(aimAt, cachedAimPart, dt)
            else
                cachedAimPart = nil
            end
        end
    end
    pcall(doRapidFire, dt)
    local ok2 = pcall(doTriggerBot, dt)
    if not ok2 then triggerQueued = false end
end))

-- ------------------------------------------------------------ skin/weapon unlocker (Rivals only)
-- Rivals-style skin changers are client-side cosmetic swaps, not a server unlock: they clone a skin
-- model out of the game's own skin-storage folder, rename the clone to match the live weapon's name,
-- and drop it into the viewmodel path in place of the default-skin model -- nothing is sent to the
-- server, so there's nothing for the server to reject. That's the technique this wires up below.
-- I don't have Rivals' exact folder/instance names memorized (not public, change per update), so this
-- scans for the likely containers by name and prints what it actually finds -- "Scan" tells you (and
-- me) the real names so the next pass can target them exactly instead of guessing by keyword.
local SKIN_FOLDER_HINTS = { "skin", "cosmetic", "wrap", "case", "crate" }
local VIEWMODEL_HINTS = { "viewmodel", "fpsarms", "firstperson", "armmodel", "handmodel" }
local REMOTE_KEYWORDS = { "skin", "cosmetic", "equip", "loadout", "unlock", "owned", "purchase", "inventory" }

-- FILL: once "Scan" tells you the real skin-folder/viewmodel names, you can hardcode exact paths here
-- instead of relying on the name-guessing scan -- faster and more reliable than the generic version.
-- this walks whatever root it's given (in the worst case the WHOLE Workspace, 4 levels deep) with zero
-- yields -- on a crowded Rivals hub that's tens of thousands of instances with no single pause, which is
-- the real cause of the "works a second then 0 fps" freeze: the executor's own watchdog logs show this
-- exact call chain stuck for 15+ seconds straight, which is long enough to hard-freeze the whole client
-- (Lua on the main thread blocks everything else until it either finishes or the watchdog kills it).
-- a hard instance-count budget with a yield every so often means this can NEVER again block for more
-- than a frame or two at a time, no matter how big `root` turns out to be.
local function findByNameHints(root, hints, maxDepth, wantRemotes)
    local found = {}
    local visited = 0
    local function scan(inst, depth)
        if depth > maxDepth then return end
        local ok, children = pcall(function() return inst:GetChildren() end)
        if not ok then return end
        for _, child in ipairs(children) do
            visited = visited + 1
            if visited % 300 == 0 then task.wait() end -- yield regularly so a huge tree can't hang the thread
            if visited > 20000 then return end -- hard stop -- this was only ever meant to scan a small corner of the game
            local okCls, cls = pcall(function() return child.ClassName end)
            if okCls then
                local lname = child.Name:lower()
                local isRemote = cls == "RemoteEvent" or cls == "RemoteFunction"
                if wantRemotes == isRemote then
                    for _, h in ipairs(hints) do
                        if lname:find(h, 1, true) then found[#found + 1] = child; break end
                    end
                end
                if not isRemote then scan(child, depth + 1) end
            end
        end
    end
    pcall(scan, root, 0)
    return found
end

local function findSkinRemotes() return findByNameHints(ReplicatedStorage, REMOTE_KEYWORDS, 5, true) end

-- real path first: PlayerScripts.Assets.ViewModels.Weapons' own children ARE the live weapon viewmodels.
-- falls back to the old generic scan only if that path isn't there (future Rivals update, or this
-- running in some other game via the same loader).
local function findViewmodels()
    local vmRoot = getViewmodelsRoot()
    if vmRoot then
        local weapons = vmRoot:FindFirstChild("Weapons")
        if weapons then
            -- real path confirmed to exist (we're in Rivals) -- it just has no weapon in it RIGHT NOW
            -- (common in the hub/lobby before you've equipped anything). That's not "wrong game", so
            -- don't fall through to the expensive whole-Workspace scan below -- just report nothing yet.
            return weapons:GetChildren()
        end
    end
    -- only reaches here when the real Rivals path genuinely isn't there at all (a different game, or
    -- this loader reused elsewhere) -- the broad scan is the last resort for that case, not for "no
    -- weapon equipped yet", which is the common case that used to wrongly trigger it every time.
    local all = {}
    for _, root in ipairs({ Workspace, Workspace.CurrentCamera, LP }) do
        if root then
            for _, f in ipairs(findByNameHints(root, VIEWMODEL_HINTS, 4, false)) do all[#all + 1] = f end
        end
    end
    return all
end

-- real path first: every sibling of "Weapons" (and "OriginalBackups") under ViewModels is one of the
-- seasonal "skin case" folders -- their contents are the actual individual skins, not one folder per
-- weapon, so these get matched to viewmodels by the skin MODEL's own name, not the case folder's name
-- (see collectSkinModels below). falls back to the old generic ReplicatedStorage scan if not found.
local function findSkinFolders()
    local vmRoot = getViewmodelsRoot()
    if vmRoot then
        local out = {}
        for _, child in ipairs(vmRoot:GetChildren()) do
            if child.Name ~= "Weapons" and child.Name ~= "OriginalBackups" and (child:IsA("Folder") or child:IsA("Model")) then
                out[#out + 1] = child
            end
        end
        if #out > 0 then return out end
    end
    return findByNameHints(ReplicatedStorage, SKIN_FOLDER_HINTS, 5, false)
end

-- flattens every skin case folder down to the individual skin Models/Tools inside them -- this is the
-- real unit of "one skin", regardless of which case it came from
local function collectSkinModels(skinFolders)
    local models = {}
    local visited = 0
    for _, sf in ipairs(skinFolders) do
        local ok, descendants = pcall(function() return sf:GetDescendants() end)
        if ok then
            for _, m in ipairs(descendants) do
                visited = visited + 1
                if visited % 300 == 0 then task.wait() end
                if m:IsA("Model") or m:IsA("Tool") then models[#models + 1] = m end
            end
        end
    end
    return models
end

-- classes that matter FUNCTIONALLY (scripts, attachments the gun code fires effects/raycasts from,
-- sounds, value objects, joints) as opposed to purely visual ones (parts/meshes/decals/textures).
local PRESERVE_CLASSES = {
    Script = true, LocalScript = true, ModuleScript = true, Attachment = true, Sound = true,
    RemoteEvent = true, RemoteFunction = true, BindableEvent = true, BindableFunction = true,
    NumberValue = true, IntValue = true, StringValue = true, BoolValue = true, ObjectValue = true,
    Motor6D = true, Weld = true, WeldConstraint = true, Configuration = true,
}

-- copies every functional (non-visual) descendant that exists on the ORIGINAL viewmodel but is missing
-- (by Name) on the skin clone, before the original gets destroyed. This is the fix for "a veces el arma
-- no hace daño" after equipping a skin: a plain clone-and-replace only swaps what the skin model's own
-- source happens to include, which is normally just the visual parts -- if the game fires damage off a
-- raycast anchored to a specific Attachment (muzzle point), or a LocalScript/RemoteEvent that lived on
-- the original model, a skin clone that doesn't have one loses that functionality entirely and the gun
-- goes cosmetic-only (fires, looks right, but the hit never registers). Motor6D/Weld joints get their
-- Part0/Part1 re-pointed at the clone's own same-named parts, since cloning them as-is would otherwise
-- leave them referencing parts that are about to be destroyed.
local function transplantFunctionalParts(original, clone)
    local cloneNames = {}
    for _, d in ipairs(clone:GetDescendants()) do cloneNames[d.Name] = true end
    local ok, descendants = pcall(function() return original:GetDescendants() end)
    if not ok then return end
    -- belt-and-suspenders: if `original` ever turns out to be something way bigger than one weapon
    -- viewmodel (findViewmodels() should prevent that now, but this makes sure it can never hang the
    -- client for 15+ seconds again even if it does), bail instead of walking the whole thing.
    if #descendants > 2000 then return end
    for i, d in ipairs(descendants) do
        if i % 300 == 0 then task.wait() end
        if PRESERVE_CLASSES[d.ClassName] and not cloneNames[d.Name] then
            local okC, copy = pcall(function() return d:Clone() end)
            if okC and copy then
                pcall(function()
                    if copy:IsA("Motor6D") or copy:IsA("Weld") or copy:IsA("WeldConstraint") then
                        if copy.Part0 then local p = clone:FindFirstChild(copy.Part0.Name, true); if p then copy.Part0 = p end end
                        if copy.Part1 then local p = clone:FindFirstChild(copy.Part1.Name, true); if p then copy.Part1 = p end end
                    end
                    local parentName = d.Parent and d.Parent.Name
                    local target = (parentName and clone:FindFirstChild(parentName, true)) or clone
                    copy.Parent = target
                end)
            end
        end
    end
end

-- the real technique: pick a random skin Model/Tool out of each matched skin folder, clone it, rename
-- the clone to the live viewmodel's current name, and swap it in -- same as the public "all skins
-- unlocker" scripts do, entirely client-side (nothing fired to the server for this part)
local function cloneSkinsIntoViewmodels()
    local swapped = 0
    local skinFolders, viewmodels = findSkinFolders(), findViewmodels()
    local allModels = collectSkinModels(skinFolders)
    for _, vm in ipairs(viewmodels) do
        local vname = vm.Name:lower()
        local matches = {}
        for _, m in ipairs(allModels) do
            local mname = m.Name:lower()
            if mname:find(vname, 1, true) or vname:find(mname, 1, true) then matches[#matches + 1] = m end
        end
        if #matches > 0 then
            pcall(function()
                local clone = matches[math.random(1, #matches)]:Clone()
                transplantFunctionalParts(vm, clone)
                clone.Name = vm.Name
                clone.Parent = vm.Parent
                vm:Destroy()
                swapped = swapped + 1
            end)
        end
    end
    return swapped, #skinFolders, #viewmodels
end

-- keeps every weapon skinned, not just whatever happened to be equipped the moment you hit "Unlock
-- all": Rivals only instantiates the CURRENTLY equipped weapon's viewmodel under Weapons, so a one-shot
-- scan only ever skins that one gun -- switch weapons and the new viewmodel comes in fresh, unskinned.
-- This watches the Weapons folder and re-applies the moment any new weapon viewmodel appears, so every
-- weapon you ever equip during the session gets a skin automatically, not just the first one scanned.
local weaponsWatchConn = nil
local function watchViewmodelsForAutoSkin()
    if weaponsWatchConn then return end -- already watching, don't double-connect
    local vmRoot = getViewmodelsRoot()
    local weapons = vmRoot and vmRoot:FindFirstChild("Weapons")
    if not weapons then return end
    weaponsWatchConn = conn(weapons.ChildAdded:Connect(function(vm)
        if not cfg.autoSkin then return end
        task.wait(0.1) -- let the new viewmodel finish settling in before touching it
        pcall(function()
            local allModels = collectSkinModels(findSkinFolders())
            local vname = vm.Name:lower()
            local matches = {}
            for _, m in ipairs(allModels) do
                local mname = m.Name:lower()
                if mname:find(vname, 1, true) or vname:find(mname, 1, true) then matches[#matches + 1] = m end
            end
            if #matches > 0 and vm.Parent then
                local clone = matches[math.random(1, #matches)]:Clone()
                transplantFunctionalParts(vm, clone)
                clone.Name = vm.Name
                clone.Parent = vm.Parent
                vm:Destroy()
            end
        end)
    end))
end

-- secondary attempt for anything actually gated behind a remote (ownership flags, case openings, etc.)
-- -- harmless if nothing matches these argument shapes, each try is pcall'd on its own
local function fireUnlockRemotes()
    local remotes = findSkinRemotes()
    local attempts = 0
    for _, r in ipairs(remotes) do
        attempts = attempts + 1
        if r:IsA("RemoteEvent") then
            pcall(function() r:FireServer() end)
            pcall(function() r:FireServer(true) end)
        else
            pcall(function() r:InvokeServer() end)
        end
    end
    return #remotes, attempts
end

local function applyAllSkins()
    if not gameState.isRivals then return 0, 0, 0, 0 end
    local swapped, folders, vms = cloneSkinsIntoViewmodels()
    local remoteCount, remoteAttempts = fireUnlockRemotes()
    return swapped, folders, vms, remoteCount, remoteAttempts
end

-- groups found skin folders into weapon categories by keyword, purely for the Skins tab's browser UI --
-- doesn't need to match Rivals' real category names, just needs to sort things sensibly for browsing
local CATEGORY_KEYWORDS = {
    Primary = { "rifle", "ak", "m4", "smg", "lmg", "carbine", "vector", "mp5", "scar" },
    Secondary = { "pistol", "deagle", "glock", "secondary", "revolver" },
    Sniper = { "sniper", "awp", "bolt", "scout" },
    Shotgun = { "shotgun", "spas", "pump" },
    Melee = { "knife", "melee", "machete", "bat", "axe", "blade" },
}
local CATEGORY_COLORS = {
    Primary = Color3.fromRGB(235, 90, 90), Secondary = Color3.fromRGB(80, 160, 255),
    Sniper = Color3.fromRGB(90, 210, 140), Shotgun = Color3.fromRGB(230, 180, 60),
    Melee = Color3.fromRGB(190, 130, 230), Other = Color3.fromRGB(170, 172, 184),
}
local function categorize(name)
    local lname = name:lower()
    for cat, kws in pairs(CATEGORY_KEYWORDS) do
        for _, kw in ipairs(kws) do
            if lname:find(kw, 1, true) then return cat end
        end
    end
    return "Other"
end

-- equips one specific skin Model/Tool (not a whole folder) onto whichever live viewmodel its name
-- matches -- this is what the browser's per-item "Equip" button calls now that skins are listed
-- individually (see buildSkinBrowser) instead of one row per case folder
local function equipOneSkin(skinModel)
    local viewmodels = findViewmodels()
    local sname = skinModel.Name:lower()
    for _, vm in ipairs(viewmodels) do
        local vname = vm.Name:lower()
        if sname:find(vname, 1, true) or vname:find(sname, 1, true) then
            return pcall(function()
                local clone = skinModel:Clone()
                transplantFunctionalParts(vm, clone)
                clone.Name = vm.Name
                clone.Parent = vm.Parent
                vm:Destroy()
            end)
        end
    end
    return false
end

-- ------------------------------------------------------------ menu  (dark hub style: left icon rail + stat rows)
local function mk(cls, props, parent)
    local o = Instance.new(cls)
    for k, v in pairs(props) do o[k] = v end
    o.Parent = parent
    return o
end

local ACCENT = Color3.fromRGB(80, 160, 255)
local BG, PANEL, ROW = Color3.fromRGB(14, 15, 20), Color3.fromRGB(20, 21, 27), Color3.fromRGB(27, 28, 36)

local gui = mk("ScreenGui", { Name = HttpService:GenerateGUID(false), ResetOnSpawn = false, Enabled = false, DisplayOrder = 999 },
    (gethui and gethui()) or game:GetService("CoreGui"))
local main = mk("Frame", { Size = UDim2.fromOffset(600, 460), Position = UDim2.fromOffset(100, 100),
    BackgroundColor3 = BG, BorderSizePixel = 0, ClipsDescendants = true }, gui)
mk("UICorner", { CornerRadius = UDim.new(0, 12) }, main)
-- the panel has a LOT of perpetual ambient animation loops (tint spin, border breathing, glow blobs,
-- drifting grid/particles, sweep light, CRT scanline, idle pill glows...) and every one of them used to
-- keep tweening forever regardless of whether the menu was even open -- that's a steady, pointless CPU
-- cost for the whole session and a real, legitimate source of "da mucho lag" on top of whatever ESP is
-- doing. Every one of those loops now opens with this: it blocks (cheaply, re-checking twice a second)
-- while the menu is closed, so none of them do any work at all unless you're actually looking at the panel.
local function pauseWhileMenuClosed()
    while alive and not gui.Enabled do task.wait(0.5) end
end
local mainStroke = mk("UIStroke", { Color = Color3.fromRGB(80, 160, 255), Thickness = 1, Transparency = 0.55 }, main)
mk("UIGradient", { Color = ColorSequence.new(Color3.fromRGB(120, 180, 255), Color3.fromRGB(60, 70, 110)), Rotation = 45 }, mainStroke)

-- soft drop shadow so the panel reads as a raised card, not flat against the game world
local shadow = mk("Frame", { Size = main.Size + UDim2.fromOffset(20, 26), Position = main.Position - UDim2.fromOffset(10, 8),
    BackgroundColor3 = Color3.fromRGB(0, 0, 0), BackgroundTransparency = 0.5, BorderSizePixel = 0, ZIndex = 0 }, gui)
mk("UICorner", { CornerRadius = UDim.new(0, 22) }, shadow)
main:GetPropertyChangedSignal("Position"):Connect(function() shadow.Position = main.Position - UDim2.fromOffset(10, 8) end)
main:GetPropertyChangedSignal("Size"):Connect(function() shadow.Size = main.Size + UDim2.fromOffset(20, 26) end)

-- small slide-up/fade toast for save/load/unload/skin feedback -- cheap, one-shot, no per-frame cost once it's gone
local function toast(msg)
    local t = mk("Frame", { Size = UDim2.fromOffset(220, 36), AnchorPoint = Vector2.new(0.5, 1),
        Position = UDim2.new(0.5, 0, 1, 0), BackgroundColor3 = Color3.fromRGB(18, 19, 25), BackgroundTransparency = 1,
        ZIndex = 50 }, main)
    mk("UICorner", { CornerRadius = UDim.new(0, 9) }, t)
    local stroke = mk("UIStroke", { Thickness = 1, Transparency = 1, Color = ACCENT }, t)
    local lbl = mk("TextLabel", { Size = UDim2.new(1, -16, 1, 0), Position = UDim2.fromOffset(8, 0), BackgroundTransparency = 1,
        Text = msg, Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = Color3.new(1, 1, 1),
        TextTransparency = 1, TextWrapped = true, ZIndex = 50 }, t)
    TweenService:Create(t, TweenInfo.new(0.18), { BackgroundTransparency = 0.1, Position = UDim2.new(0.5, 0, 1, -14) }):Play()
    TweenService:Create(stroke, TweenInfo.new(0.18), { Transparency = 0.3 }):Play()
    TweenService:Create(lbl, TweenInfo.new(0.18), { TextTransparency = 0 }):Play()
    task.delay(1.6, function()
        if not t or not t.Parent then return end
        TweenService:Create(t, TweenInfo.new(0.25), { BackgroundTransparency = 1, Position = UDim2.new(0.5, 0, 1, 0) }):Play()
        TweenService:Create(stroke, TweenInfo.new(0.25), { Transparency = 1 }):Play()
        local tw = TweenService:Create(lbl, TweenInfo.new(0.25), { TextTransparency = 1 })
        tw:Play(); tw.Completed:Connect(function() pcall(function() t:Destroy() end) end)
    end)
end

-- ambient moving tint so the panel has life even on an executor that can't load the custom background photo
local tintGrad = mk("UIGradient", { Color = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Color3.fromRGB(40, 70, 120)),
    ColorSequenceKeypoint.new(0.5, Color3.fromRGB(10, 10, 16)),
    ColorSequenceKeypoint.new(1, Color3.fromRGB(90, 40, 110)),
}), Transparency = NumberSequence.new(0.55), Rotation = 0 })
local function spinTint()
    tintGrad.Rotation = 0
    TweenService:Create(tintGrad, TweenInfo.new(14, Enum.EasingStyle.Linear), { Rotation = 360 }):Play()
end
task.spawn(function() while alive do pauseWhileMenuClosed(); spinTint(); task.wait(14) end end)

-- slow breathing glow on the panel's outer stroke, so the border feels alive even when idle
task.spawn(function()
    while alive do
        pauseWhileMenuClosed()
        TweenService:Create(mainStroke, TweenInfo.new(2.2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Transparency = 0.3, Thickness = 1.4 }):Play()
        task.wait(2.2)
        if not alive then break end
        TweenService:Create(mainStroke, TweenInfo.new(2.2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Transparency = 0.55, Thickness = 1 }):Play()
        task.wait(2.2)
    end
end)

-- this layer carries the panel's visual content whether or not the background photo manages to load
-- on the user's executor (writefile/getcustomasset aren't guaranteed everywhere) -- so it's built to
-- look complete entirely on its own: particles, soft glow orbs, and a drifting tech-grid pattern
local particleLayer = mk("Frame", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, ZIndex = 0, ClipsDescendants = true }, main)

-- two large, very soft radial glow blobs that slowly drift and breathe -- built from several stacked
-- circles of shrinking size and rising transparency to fake a soft blur with plain Frames
local GLOW_COLORS = { Color3.fromRGB(80, 160, 255), Color3.fromRGB(150, 90, 220) }
for gi = 1, 2 do
    local blob = mk("Frame", { Size = UDim2.fromOffset(0, 0), BackgroundTransparency = 1,
        Position = UDim2.new(gi == 1 and 0.15 or 0.85, 0, gi == 1 and 0.2 or 0.75, 0), ZIndex = 0 }, particleLayer)
    for ring = 1, 4 do
        local sz = ring * 50
        local c = mk("Frame", { Size = UDim2.fromOffset(sz, sz), AnchorPoint = Vector2.new(0.5, 0.5),
            BackgroundColor3 = GLOW_COLORS[gi], BackgroundTransparency = 0.88 + ring * 0.025, BorderSizePixel = 0, ZIndex = 0 }, blob)
        mk("UICorner", { CornerRadius = UDim.new(1, 0) }, c)
    end
    task.spawn(function()
        task.wait(gi * 1.5)
        while blob and blob.Parent and alive do
            pauseWhileMenuClosed()
            local goal = UDim2.new(math.random(5, 95) / 100, 0, math.random(5, 95) / 100, 0)
            local dur = math.random(90, 140) / 10
            TweenService:Create(blob, TweenInfo.new(dur, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Position = goal }):Play()
            task.wait(dur)
        end
    end)
end

-- a loose drifting tech-grid: a handful of thin diagonal lines that slide sideways very slowly, giving
-- the card a "HUD" texture even on a flat background
for i = 1, 4 do
    local line = mk("Frame", { Size = UDim2.fromOffset(2, 760), Rotation = 24, BackgroundColor3 = Color3.fromRGB(80, 160, 255),
        BackgroundTransparency = 0.93, BorderSizePixel = 0, Position = UDim2.fromOffset(-100 + i * 110, -150), ZIndex = 0 }, particleLayer)
    task.spawn(function()
        task.wait(math.random() * 2)
        while line and line.Parent and alive do
            pauseWhileMenuClosed()
            local dur = math.random(140, 220) / 10
            TweenService:Create(line, TweenInfo.new(dur, Enum.EasingStyle.Linear), { Position = line.Position + UDim2.fromOffset(40, 0) }):Play()
            task.wait(dur)
            if not (line and line.Parent and alive) then break end
            line.Position = line.Position - UDim2.fromOffset(40, 0)
        end
    end)
end

-- small drifting particles, more of them and in a mix of colors/sizes than before so this layer
-- reads as "full of content" on its own, not just a handful of dots
local PARTICLE_COLORS = { ACCENT, Color3.fromRGB(150, 90, 220), Color3.new(1, 1, 1) }
for i = 1, 8 do
    local size = math.random(2, 5)
    local p = mk("Frame", { Size = UDim2.fromOffset(size, size), BackgroundColor3 = PARTICLE_COLORS[math.random(1, #PARTICLE_COLORS)],
        BackgroundTransparency = 0.65 + math.random() * 0.2, BorderSizePixel = 0, ZIndex = 0,
        Position = UDim2.new(math.random(), 0, math.random(), 0) }, particleLayer)
    mk("UICorner", { CornerRadius = UDim.new(1, 0) }, p)
    task.spawn(function()
        task.wait(math.random() * 3)
        while p and p.Parent and alive do
            pauseWhileMenuClosed()
            local goal = UDim2.new(math.random(), math.random(-20, 20), math.random(), math.random(-20, 20))
            local dur = math.random(60, 100) / 10
            TweenService:Create(p, TweenInfo.new(dur, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Position = goal }):Play()
            task.wait(dur)
        end
    end)
end

-- ---- background photo: decoded from a bundled base64 jpg, written to disk once, loaded
-- through getcustomasset (Synapse/most modern executors). Silently falls back to a flat
-- dark panel if the executor can't do custom assets or can't write files.
local BG_B64 = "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"
local function b64decode(data)
    local b = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    data = data:gsub("[^" .. b .. "=]", "")
    return (data:gsub(".", function(x)
        if x == "=" then return "" end
        local r, f = "", (b:find(x) - 1)
        for i = 6, 1, -1 do r = r .. (f % 2 ^ i - f % 2 ^ (i - 1) > 0 and "1" or "0") end
        return r
    end):gsub("%d%d%d?%d?%d?%d?%d?%d?", function(x)
        if #x ~= 8 then return "" end
        local c = 0
        for i = 1, 8 do c = c + (x:sub(i, i) == "1" and 2 ^ (8 - i) or 0) end
        return string.char(c)
    end))
end
-- the cat photo fills the whole card at near-full visibility (like the reference look) -- a dark
-- vertical gradient over it (darkest at the bottom, where the row list lives) is what keeps the
-- controls readable instead of a flat dimming tint over the entire thing
local bgImage = mk("ImageLabel", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, ScaleType = Enum.ScaleType.Crop,
    ImageTransparency = 0, ZIndex = 0 }, main)
mk("UICorner", { CornerRadius = UDim.new(0, 12) }, bgImage)
-- this is the exact cat/desk photo you sent as the reference -- confirmed byte-for-byte, it's already
-- embedded. Whether it actually shows up depends entirely on your executor supporting writefile/isfile/
-- getcustomasset (the standard "unified" executor file API) -- if it's missing or errors, print exactly
-- why instead of silently falling back, so we know what we're dealing with instead of guessing
local bgLoadStatus = "ok"
local okBg, errBg = pcall(function()
    if not writefile then bgLoadStatus = "no writefile"; return end
    if not isfile then bgLoadStatus = "no isfile"; return end
    if not getcustomasset then bgLoadStatus = "no getcustomasset"; return end
    -- v2 filename + ALWAYS rewrite the bytes (never "if not isfile(path) then"): earlier rounds of this
    -- script could have written a bad/incomplete jpg under the old "lilcheat_bg.jpg" name, and since that
    -- old code only wrote the file once and reused it forever after, a stale broken file from before would
    -- silently keep failing to load even after the embedded photo itself got fixed. Rewriting every launch
    -- under a new name makes that impossible to get stuck on again.
    local path = "lilcheat_bg_v2.jpg"
    local raw = b64decode(BG_B64)
    if #raw < 100 then bgLoadStatus = "decoded image is empty/too small (" .. #raw .. " bytes)"; return end
    local okWrite, writeErr = pcall(writefile, path, raw)
    if not okWrite then bgLoadStatus = "writefile error: " .. tostring(writeErr); return end
    if not isfile(path) then bgLoadStatus = "wrote file but isfile() says it's not there"; return end
    local img = getcustomasset(path)
    if not img or img == "" then bgLoadStatus = "getcustomasset returned nothing"; return end
    bgImage.Image = img
end)
if not okBg then bgLoadStatus = "error: " .. tostring(errBg) end
if bgLoadStatus ~= "ok" then
    warn("[Lil Cheat] background photo didn't load (" .. bgLoadStatus .. ") -- your executor doesn't support " ..
         "the file functions this needs, so it's using the animated gradient instead. Tell me this exact " ..
         "message and I can try a different loading method.")
end

-- ------------------------------------------------------------ menu open/close + Insert keybind
-- wired up THIS early (right after the background photo, well before the sidebar/tabs/pages are built)
-- and wrapped in pcall on every call site, on purpose: everything below this point (nav icons, toggles,
-- sliders, the skin browser, etc.) is a lot of code, and if any single piece of it ever throws, it must
-- NOT be able to take the menu-toggle keybind down with it. That exact failure mode (a bug deep in page-
-- building code silently killing the rest of the script before the keybind got wired) is what caused
-- "Insert does nothing" before -- this ordering makes that class of bug impossible to repeat.
local FULL_SIZE = main.Size
local menuOpen = false
local mainScale = mk("UIScale", { Scale = 1 }, main)
local bgWarningShown = false
local function openMenu()
    gui.Enabled = true
    main.Size = UDim2.fromOffset(0, 0)
    mainScale.Scale = 0.85
    TweenService:Create(main, TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Size = FULL_SIZE }):Play()
    TweenService:Create(mainScale, TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
    -- surface the background-photo diagnosis as a toast too, once, since most people never check
    -- F9/console -- this is the thing to screenshot and send back if the photo still won't show
    if bgLoadStatus ~= "ok" and not bgWarningShown then
        bgWarningShown = true
        task.delay(0.3, function() pcall(toast, "No photo bg: " .. bgLoadStatus) end)
    end
end
local function closeMenu()
    local t = TweenService:Create(main, TweenInfo.new(0.16, Enum.EasingStyle.Quad, Enum.EasingDirection.In), { Size = UDim2.fromOffset(0, 0) })
    t.Completed:Connect(function() gui.Enabled = false; main.Size = FULL_SIZE end)
    t:Play()
end
conn(UIS.InputBegan:Connect(function(i, gp)
    if gp then return end
    if i.KeyCode == MENU_KEY then
        menuOpen = not menuOpen
        local ok, err = pcall(function() if menuOpen then openMenu() else closeMenu() end end)
        if not ok then
            -- last-resort fallback: force the gui visible/invisible directly even if the nice open/close
            -- animation errored for some reason, so the menu is never permanently stuck unreachable
            warn("[Lil Cheat] openMenu/closeMenu error: " .. tostring(err))
            gui.Enabled = menuOpen
        end
    end
end))
local tint = mk("Frame", { Size = UDim2.new(1, 0, 1, 0), BackgroundColor3 = Color3.fromRGB(8, 9, 13),
    BackgroundTransparency = 0.25, ZIndex = 0 }, main)
mk("UICorner", { CornerRadius = UDim.new(0, 12) }, tint)
mk("UIGradient", { Rotation = 90, Transparency = NumberSequence.new({
    NumberSequenceKeypoint.new(0, 0.55), NumberSequenceKeypoint.new(0.35, 0.3), NumberSequenceKeypoint.new(1, 0),
}) }, tint)
tintGrad.Parent = tint
-- re-parenting to the same parent bumps it to the end of the sibling list, i.e. on top -- this is what
-- actually fixes the particles/glow/grid being invisible: they were built earlier in the file than the
-- dark tint overlay, so the tint was drawing over them and muting them to almost nothing
particleLayer.Parent = main

-- one soft diagonal light sweep that drifts across the whole card every few seconds -- cheap (one
-- frame, one tween loop) but reads as "this panel is alive", like a glare catching the photo
local sweep = mk("Frame", { Size = UDim2.fromOffset(160, 700), Rotation = 24, BackgroundTransparency = 1,
    Position = UDim2.fromOffset(-200, -120), ZIndex = 1 }, main)
mk("UIGradient", { Rotation = 0, Transparency = NumberSequence.new({
    NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.88), NumberSequenceKeypoint.new(1, 1),
}), Color = ColorSequence.new(Color3.new(1, 1, 1)) }, sweep)
sweep.BackgroundTransparency = 0
sweep.BackgroundColor3 = Color3.new(1, 1, 1)
task.spawn(function()
    while alive do
        pauseWhileMenuClosed()
        sweep.Position = UDim2.fromOffset(-200, -120)
        TweenService:Create(sweep, TweenInfo.new(2.6, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Position = UDim2.fromOffset(700, -120) }):Play()
        task.wait(6)
        if not alive then break end
    end
end)

-- CRT-style static scan band: a wide (300px) translucent strip that scrolls top-to-bottom on a loop,
-- with a quick opacity flicker each pass so it reads as a scanning static line, not just a moving bar
local staticLine = mk("Frame", { Size = UDim2.new(1, 0, 0, 300), Position = UDim2.fromOffset(0, -300),
    BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 1, ZIndex = 1, ClipsDescendants = true }, main)
mk("UIGradient", { Rotation = 90, Transparency = NumberSequence.new({
    NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.15, 0.94), NumberSequenceKeypoint.new(0.5, 0.88),
    NumberSequenceKeypoint.new(0.85, 0.94), NumberSequenceKeypoint.new(1, 1),
}) }, staticLine)
-- a handful of thin horizontal lines inside the band so it reads as static/interference, not a solid glow
for i = 1, 6 do
    mk("Frame", { Size = UDim2.new(1, 0, 0, 1), Position = UDim2.fromOffset(0, (i - 1) * 50 + math.random(0, 20)),
        BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.75, BorderSizePixel = 0 }, staticLine)
end
task.spawn(function()
    while alive do
        pauseWhileMenuClosed()
        staticLine.Position = UDim2.fromOffset(0, -300)
        staticLine.BackgroundTransparency = 1
        TweenService:Create(staticLine, TweenInfo.new(0.08), { BackgroundTransparency = 0.9 }):Play()
        TweenService:Create(staticLine, TweenInfo.new(3.2, Enum.EasingStyle.Linear), { Position = UDim2.fromOffset(0, 760) }):Play()
        task.wait(3.1)
        if not alive then break end
        TweenService:Create(staticLine, TweenInfo.new(0.2), { BackgroundTransparency = 1 }):Play()
        task.wait(2.2)
    end
end)

-- slider/cycle/button rows are more transparent now (0.45 vs the old 0.28) so the photo reads through
-- them too, closer to the reference's flat text-over-photo look; toggles go further still (fully
-- transparent rows, handled in toggle() itself) since checkboxes don't need a card at all
local PANEL_T, ROW_T = 0.4, 0.45

local header = mk("Frame", { Size = UDim2.new(1, 0, 0, 46), BackgroundTransparency = 1 }, main)
local logo = mk("Frame", { Size = UDim2.fromOffset(30, 30), Position = UDim2.fromOffset(10, 8),
    BackgroundColor3 = ACCENT, ClipsDescendants = true }, header)
mk("UICorner", { CornerRadius = UDim.new(0, 8) }, logo)
-- slow breathing pulse on the logo so the header isn't a static corner
local logoScale = mk("UIScale", { Scale = 1 }, logo)
TweenService:Create(logoScale, TweenInfo.new(1.8, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true), { Scale = 1.08 }):Play()
local logoFallback = mk("TextLabel", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1,
    Text = "LC", Font = Enum.Font.GothamBlack, TextSize = 15, TextColor3 = Color3.new(1, 1, 1) }, logo)
-- your own X mark, bundled the same way as the background photo: decoded + written once, loaded via getcustomasset
local LOGO_B64 = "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"
pcall(function()
    if writefile and getcustomasset and isfile then
        local path = "lilcheat_logo.png"
        if not isfile(path) then writefile(path, b64decode(LOGO_B64)) end
        local img = mk("ImageLabel", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1,
            Image = getcustomasset(path), ScaleType = Enum.ScaleType.Fit }, logo)
        logoFallback.Visible = false
    end
end)
mk("TextLabel", { Size = UDim2.fromOffset(160, 18), Position = UDim2.fromOffset(48, 8), BackgroundTransparency = 1,
    Text = "Lil Cheat", Font = Enum.Font.GothamBold, TextSize = 16, TextColor3 = Color3.new(1, 1, 1), TextXAlignment = Enum.TextXAlignment.Left }, header)
mk("TextLabel", { Size = UDim2.fromOffset(160, 14), Position = UDim2.fromOffset(48, 25), BackgroundTransparency = 1,
    Text = "INSERT to hide", Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Color3.fromRGB(200, 202, 212), TextXAlignment = Enum.TextXAlignment.Left }, header)

local searchBox = mk("TextBox", { Size = UDim2.fromOffset(150, 26), Position = UDim2.new(1, -160, 0, 10),
    BackgroundColor3 = Color3.fromRGB(26, 28, 36), BackgroundTransparency = 0.25, BorderSizePixel = 0,
    PlaceholderText = "Search", Text = "", Font = Enum.Font.Gotham, TextSize = 13, TextColor3 = Color3.new(1, 1, 1),
    PlaceholderColor3 = Color3.fromRGB(150, 152, 164), ClearTextOnFocus = false }, header)
mk("UICorner", { CornerRadius = UDim.new(0, 8) }, searchBox)
mk("UIPadding", { PaddingLeft = UDim.new(0, 10) }, searchBox)

local divider = mk("Frame", { Size = UDim2.new(1, 0, 0, 1), Position = UDim2.fromOffset(0, 49), BorderSizePixel = 0 }, main)
local dividerGrad = mk("UIGradient", { Color = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Color3.fromRGB(10, 11, 15)),
    ColorSequenceKeypoint.new(0.5, ACCENT),
    ColorSequenceKeypoint.new(1, Color3.fromRGB(10, 11, 15)),
}) }, divider)
-- light sweeping back and forth across the header divider, a cheap always-on "it's alive" touch
TweenService:Create(dividerGrad, TweenInfo.new(2.4, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
    { Offset = Vector2.new(0.6, 0) }):Play()

-- drag
do
    local dragging, start, startPos
    conn(header.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging, start, startPos = true, i.Position, main.Position end
    end))
    conn(UIS.InputChanged:Connect(function(i)
        if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then
            local d = i.Position - start
            main.Position = UDim2.fromOffset(startPos.X.Offset + d.X, startPos.Y.Offset + d.Y)
        end
    end))
    conn(UIS.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
    end))
end

-- left sidebar nav (own layout: icon rail + labels), content pages fill the rest of the panel
local SIDEBAR_W = 64 -- icon-only rail now (was 108 with text labels inline) -- names moved to a hover tooltip
local sidebar = mk("Frame", { Size = UDim2.new(0, SIDEBAR_W, 1, -50), Position = UDim2.fromOffset(0, 50),
    BackgroundColor3 = Color3.fromRGB(10, 11, 15), BackgroundTransparency = 0.25, BorderSizePixel = 0 }, main)
local navLayout = mk("UIListLayout", { Padding = UDim.new(0, 6), HorizontalAlignment = Enum.HorizontalAlignment.Center }, sidebar)
mk("UIPadding", { PaddingTop = UDim.new(0, 8), PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6) }, sidebar)

-- floating tooltip for the nav rail -- parented to `main` (not the sidebar) so it draws over the content
-- area instead of being clipped at the sidebar's edge, and fades in next to whichever icon is hovered
local navTooltip = mk("TextLabel", { Size = UDim2.fromOffset(0, 26), AutomaticSize = Enum.AutomaticSize.X,
    Position = UDim2.fromOffset(SIDEBAR_W + 6, 0), BackgroundColor3 = Color3.fromRGB(14, 15, 20), BackgroundTransparency = 1,
    Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = Color3.new(1, 1, 1), TextTransparency = 1,
    TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 20 }, main)
mk("UICorner", { CornerRadius = UDim.new(0, 6) }, navTooltip)
mk("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }, navTooltip)
local navTooltipStroke = mk("UIStroke", { Thickness = 1, Color = ACCENT, Transparency = 1 }, navTooltip)
local function showNavTooltip(btn, name, color)
    navTooltip.Text = name
    navTooltip.Position = UDim2.fromOffset(SIDEBAR_W + 6, btn.AbsolutePosition.Y - main.AbsolutePosition.Y + btn.AbsoluteSize.Y / 2 - 13)
    navTooltipStroke.Color = color or ACCENT
    TweenService:Create(navTooltip, TweenInfo.new(0.12), { TextTransparency = 0, BackgroundTransparency = 0.15 }):Play()
    TweenService:Create(navTooltipStroke, TweenInfo.new(0.12), { Transparency = 0.3 }):Play()
end
local function hideNavTooltip()
    TweenService:Create(navTooltip, TweenInfo.new(0.1), { TextTransparency = 1, BackgroundTransparency = 1 }):Play()
    TweenService:Create(navTooltipStroke, TweenInfo.new(0.1), { Transparency = 1 }):Play()
end

local content = mk("Frame", { Size = UDim2.new(1, -SIDEBAR_W, 1, -50), Position = UDim2.fromOffset(SIDEBAR_W, 50), BackgroundTransparency = 1 }, main)

-- faint oversized logo watermark sitting behind the cards, bottom-right of the content area
local watermark = mk("ImageLabel", { Size = UDim2.fromOffset(190, 190), Position = UDim2.new(1, -40, 1, -40), AnchorPoint = Vector2.new(1, 1),
    BackgroundTransparency = 1, ImageTransparency = 0.9, ScaleType = Enum.ScaleType.Fit, ZIndex = 0 }, content)
pcall(function()
    if getcustomasset and isfile and isfile("lilcheat_logo.png") then watermark.Image = getcustomasset("lilcheat_logo.png") end
end)

local sectionTitle = mk("TextLabel", { Size = UDim2.new(1, -24, 0, 24), Position = UDim2.fromOffset(12, 6), BackgroundTransparency = 1,
    Font = Enum.Font.GothamBold, TextSize = 15, TextColor3 = Color3.new(1, 1, 1), TextXAlignment = Enum.TextXAlignment.Left }, content)

local pages, refreshers, tabBtns = {}, {}, {}
local searchableRows = {} -- {frame=f, text=label:lower()} pairs, built as toggle/slider/cycle rows are created

local PAGE_REST_POS = UDim2.fromOffset(12, 34)
local NAV_COLORS = {
    Combat = Color3.fromRGB(235, 70, 70), Visuals = Color3.fromRGB(70, 150, 235),
    World = Color3.fromRGB(80, 210, 120), Skins = Color3.fromRGB(230, 180, 50), Config = Color3.fromRGB(225, 227, 235),
}
-- every per-button step below is wrapped in its own pcall -- the menu-key bind no longer lives after
-- this function in file order (see the earlier comment), but this stays defensive anyway: one broken
-- tab button can now never stop the others from updating, or blow up whatever calls setActiveTab.
local function setActiveTab(name)
    for n, pg in pairs(pages) do
        pcall(function()
            if n == name then
                -- slide the newly active page in from the side instead of just popping visible
                pg.Position = UDim2.fromOffset(12 + 18, 34)
                pg.Visible = true
                TweenService:Create(pg, TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Position = PAGE_REST_POS }):Play()
            else
                pg.Visible = false
            end
        end)
    end
    for n, b in pairs(tabBtns) do
      pcall(function()
        if b:IsA("GuiButton") then -- tabBtns also holds "<name>_stroke"/"<name>_icon" entries (UIStroke/CanvasGroup,
                                    -- not buttons) -- skip those here or Tweening BackgroundColor3 on them errors
                                    -- out and would otherwise abort this whole function mid-loop
        local active = (n == name)
        local color = NAV_COLORS[n] or ACCENT
        TweenService:Create(b, TweenInfo.new(0.15), {
            BackgroundColor3 = active and color or Color3.fromRGB(18, 19, 25),
            BackgroundTransparency = active and 0.78 or 0.5,
        }):Play()
        local stroke = tabBtns[n .. "_stroke"]
        if stroke then
            TweenService:Create(stroke, TweenInfo.new(0.15), {
                Transparency = active and 0.1 or 0.65, Thickness = active and 1.6 or 1,
            }):Play()
        end
        local icon = tabBtns[n .. "_icon"]
        if icon then TweenService:Create(icon, TweenInfo.new(0.15), { GroupTransparency = active and 0 or 0.25 }):Play() end
        end
      end)
    end
    sectionTitle.Text = name
end

-- ---- vector nav icons, built from plain Frames/UIStrokes (no image assets) to match the neon
-- crosshair/eye/globe/hanger/gear reference look. Everything is positioned relative to a 26x26
-- virtual icon box centered in the button, using AnchorPoint(0.5,0.5) so it scales cleanly.
local function iRing(parent, d, thick, color, t)
    local f = mk("Frame", { Size = UDim2.fromOffset(d, d), AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0.5, 0), BackgroundTransparency = 1 }, parent)
    mk("UICorner", { CornerRadius = UDim.new(1, 0) }, f)
    mk("UIStroke", { Thickness = thick, Color = color, Transparency = t or 0 }, f)
    return f
end
local function iDot(parent, d, color, cx, cy)
    local f = mk("Frame", { Size = UDim2.fromOffset(d, d), AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, cx or 0, 0.5, cy or 0), BackgroundColor3 = color, BorderSizePixel = 0 }, parent)
    mk("UICorner", { CornerRadius = UDim.new(1, 0) }, f)
    return f
end
local function iLine(parent, len, thick, angleDeg, color, cx, cy)
    return mk("Frame", { Size = UDim2.fromOffset(len, thick), AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, cx or 0, 0.5, cy or 0), Rotation = angleDeg, BackgroundColor3 = color, BorderSizePixel = 0 }, parent)
end
local function iCurve(parent, w, h, color, t)
    -- a tall thin stroked "lens" shape, used as a stand-in for a curved globe meridian line
    local f = mk("Frame", { Size = UDim2.fromOffset(w, h), AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0.5, 0), BackgroundTransparency = 1 }, parent)
    mk("UICorner", { CornerRadius = UDim.new(1, 0) }, f)
    mk("UIStroke", { Thickness = 1.2, Color = color, Transparency = t or 0.1 }, f)
    return f
end
local NAV_ICON_BUILDERS = {
    Combat = function(ic, c) -- crosshair: ring + four ticks poking out + center dot
        iRing(ic, 17, 1.8, c)
        iLine(ic, 9, 1.8, 0, c, 0, -13); iLine(ic, 9, 1.8, 0, c, 0, 13)
        iLine(ic, 9, 1.8, 90, c, -13, 0); iLine(ic, 9, 1.8, 90, c, 13, 0)
        iDot(ic, 4, c)
    end,
    Visuals = function(ic, c) -- eye: wide stadium outline + pupil + tiny highlight
        local eye = mk("Frame", { Size = UDim2.fromOffset(26, 13), AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.new(0.5, 0, 0.5, 0), BackgroundTransparency = 1 }, ic)
        mk("UICorner", { CornerRadius = UDim.new(1, 0) }, eye)
        mk("UIStroke", { Thickness = 1.8, Color = c }, eye)
        iDot(ic, 9, c)
        iDot(ic, 3, Color3.new(1, 1, 1), -1.5, -1.5)
    end,
    World = function(ic, c) -- globe: outer ring + equator + two curved meridians
        iRing(ic, 22, 1.6, c)
        iLine(ic, 20, 1.4, 0, c)
        iCurve(ic, 10, 22, c, 0.2)
        iCurve(ic, 20, 22, c, 0.35)
    end,
    Skins = function(ic, c) -- hanger: hook loop + triangular body + bottom bar
        local hook = iRing(ic, 7, 1.6, c); hook.Position = UDim2.new(0.5, 0, 0.5, -10)
        iLine(ic, 15, 1.8, 35, c, -5.5, 2)
        iLine(ic, 15, 1.8, -35, c, 5.5, 2)
        iLine(ic, 19, 1.8, 0, c, 0, 9)
    end,
    Config = function(ic, c) -- gear: ring + center dot + 8 radial teeth
        iRing(ic, 17, 2.2, c)
        iDot(ic, 5, c)
        for i = 0, 7 do
            local ang = i * 45
            local rad = math.rad(ang)
            iLine(ic, 6, 2.2, ang, c, math.cos(rad) * 12.5, math.sin(rad) * 12.5)
        end
    end,
}

local function newPage(name)
    local color = NAV_COLORS[name] or ACCENT
    local b = mk("TextButton", { Size = UDim2.new(1, 0, 0, 48), BackgroundColor3 = Color3.fromRGB(18, 19, 25),
        BackgroundTransparency = 0.5, Text = "", AutoButtonColor = false }, sidebar)
    mk("UICorner", { CornerRadius = UDim.new(0, 8) }, b)
    local stroke = mk("UIStroke", { Thickness = 1, Color = color, Transparency = 0.65 }, b)
    mk("UIGradient", { Color = ColorSequence.new(color, color), Transparency = NumberSequence.new({
        NumberSequenceKeypoint.new(0, 0), NumberSequenceKeypoint.new(1, 0.5) }), Rotation = 45 }, stroke)
    -- small diagonal hazard-stripe accent in the corner, like the reference art
    local stripes = mk("Frame", { Size = UDim2.fromOffset(18, 48), Position = UDim2.new(1, 0, 0, 0),
        AnchorPoint = Vector2.new(1, 0), BackgroundTransparency = 1, ClipsDescendants = true, ZIndex = 0 }, b)
    for i = 0, 2 do
        mk("Frame", { Size = UDim2.fromOffset(3, 60), Position = UDim2.fromOffset(2 + i * 6, -6), Rotation = 22,
            BackgroundColor3 = color, BackgroundTransparency = 0.6 + i * 0.1, BorderSizePixel = 0 }, stripes)
    end
    local icon = mk("CanvasGroup", { Size = UDim2.fromOffset(26, 26), AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0.5, 0), BackgroundTransparency = 1, GroupTransparency = 0.25 }, b)
    local builder = NAV_ICON_BUILDERS[name]
    if builder then builder(icon, color) end
    tabBtns[name] = b
    tabBtns[name .. "_stroke"] = stroke
    tabBtns[name .. "_icon"] = icon
    b.MouseEnter:Connect(function()
        if sectionTitle.Text ~= name then TweenService:Create(b, TweenInfo.new(0.12), { BackgroundTransparency = 0.25 }):Play() end
        showNavTooltip(b, name, color)
    end)
    b.MouseLeave:Connect(function()
        if sectionTitle.Text ~= name then TweenService:Create(b, TweenInfo.new(0.12), { BackgroundTransparency = 0.5 }):Play() end
        hideNavTooltip()
    end)
    local p = mk("ScrollingFrame", { Size = UDim2.new(1, -24, 1, -38), Position = UDim2.fromOffset(12, 34), BackgroundTransparency = 1,
        Visible = false, ScrollBarThickness = 3, ScrollBarImageColor3 = ACCENT, CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y, BorderSizePixel = 0 }, content)
    mk("UIListLayout", { Padding = UDim.new(0, 8) }, p)
    pages[name] = p
    b.MouseButton1Click:Connect(function() setActiveTab(name) end)
    return p
end

local function row(page, h) return mk("Frame", { Size = UDim2.new(1, 0, 0, h or 30), BackgroundColor3 = PANEL, BackgroundTransparency = ROW_T, BorderSizePixel = 0 }, page) end

-- subtle brighten-on-hover so rows feel interactive, not just painted
local function hoverable(f, baseT)
    baseT = baseT or ROW_T
    f.MouseEnter:Connect(function() f.BackgroundTransparency = math.max(baseT - 0.12, 0) end)
    f.MouseLeave:Connect(function() f.BackgroundTransparency = baseT end)
end

-- checkbox-style toggle (square box + checkmark) with a near-transparent row so the background photo
-- shows straight through behind the label, matching the reference look instead of a card-and-pill switch
local function toggle(page, label, key)
    local f = row(page, 30); f.BackgroundTransparency = 1
    hoverable(f, 1)
    searchableRows[#searchableRows + 1] = { frame = f, text = label:lower() }
    mk("TextLabel", { Size = UDim2.new(1, -40, 1, 0), Position = UDim2.fromOffset(28, 0), BackgroundTransparency = 1,
        Text = label, Font = Enum.Font.Gotham, TextSize = 14, TextColor3 = Color3.new(1, 1, 1), TextXAlignment = Enum.TextXAlignment.Left,
        TextStrokeTransparency = 0.5, TextStrokeColor3 = Color3.new(0, 0, 0) }, f)
    local box = mk("Frame", { Size = UDim2.fromOffset(18, 18), Position = UDim2.new(0, 2, 0.5, -9),
        BackgroundColor3 = Color3.fromRGB(10, 11, 15), BackgroundTransparency = 0.25, BorderSizePixel = 0 }, f)
    mk("UICorner", { CornerRadius = UDim.new(0, 5) }, box)
    local boxStroke = mk("UIStroke", { Thickness = 1.3, Transparency = 0.25, Color = Color3.fromRGB(120, 122, 134) }, box)
    local check = mk("TextLabel", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Text = "\226\156\147",
        Font = Enum.Font.GothamBold, TextSize = 15, TextColor3 = ACCENT, TextTransparency = 1 }, box)
    local checkScale = mk("UIScale", { Scale = 0.3 }, check)
    local btn = mk("TextButton", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Text = "" }, f)
    local function r(animated)
        local on = cfg[key]
        local strokeGoal = on and ACCENT or Color3.fromRGB(120, 122, 134)
        if animated then
            TweenService:Create(boxStroke, TweenInfo.new(0.15), { Color = strokeGoal, Thickness = on and 1.6 or 1.3 }):Play()
            TweenService:Create(check, TweenInfo.new(0.15), { TextTransparency = on and 0 or 1 }):Play()
            TweenService:Create(checkScale, TweenInfo.new(on and 0.22 or 0.12, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = on and 1 or 0.3 }):Play()
        else
            boxStroke.Color = strokeGoal; check.TextTransparency = on and 0 or 1; checkScale.Scale = on and 1 or 0.3
        end
    end
    local boxScale = mk("UIScale", { Scale = 1 }, box)
    btn.MouseButton1Click:Connect(function()
        cfg[key] = not cfg[key]
        r(true) -- r() itself already pops the checkmark in via the Back-eased scale tween when turning on,
                 -- and shrinks it back out when turning off -- no separate squash pass needed on top of that
        if cfg.autoSave then save() end
        -- a quick scale-punch on the whole box too, independent of on/off, so every click feels tactile
        TweenService:Create(boxScale, TweenInfo.new(0.06), { Scale = 0.88 }):Play()
        task.delay(0.06, function()
            if boxScale and boxScale.Parent then TweenService:Create(boxScale, TweenInfo.new(0.14, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play() end
        end)
    end)
    r(); refreshers[#refreshers + 1] = r
end

local function slider(page, label, key, lo, hi, fmt)
    local f = row(page, 40); mk("UICorner", { CornerRadius = UDim.new(0, 9) }, f); hoverable(f)
    searchableRows[#searchableRows + 1] = { frame = f, text = label:lower() }
    local lbl = mk("TextLabel", { Size = UDim2.new(1, -16, 0, 16), Position = UDim2.fromOffset(10, 4), BackgroundTransparency = 1,
        Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = Color3.fromRGB(200, 200, 210), TextXAlignment = Enum.TextXAlignment.Left,
        TextStrokeTransparency = 0.5, TextStrokeColor3 = Color3.new(0, 0, 0) }, f)
    local track = mk("Frame", { Size = UDim2.new(1, -24, 0, 5), Position = UDim2.new(0, 12, 1, -13), BackgroundColor3 = ROW, BackgroundTransparency = 0.15, BorderSizePixel = 0 }, f)
    mk("UICorner", { CornerRadius = UDim.new(1, 0) }, track)
    mk("UIStroke", { Thickness = 1, Transparency = 0.55, Color = Color3.fromRGB(70, 72, 82) }, track)
    local fill = mk("Frame", { BackgroundColor3 = ACCENT, BorderSizePixel = 0, ZIndex = 2 }, track)
    mk("UICorner", { CornerRadius = UDim.new(1, 0) }, fill)
    mk("UIGradient", { Color = ColorSequence.new(Color3.fromRGB(120, 190, 255), ACCENT) }, fill)
    local handle = mk("Frame", { Size = UDim2.fromOffset(12, 12), AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0, 0, 0.5, 0), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ZIndex = 3 }, track)
    mk("UICorner", { CornerRadius = UDim.new(1, 0) }, handle)
    mk("UIStroke", { Thickness = 1.5, Color = ACCENT }, handle)
    local function r()
        local a = (cfg[key] - lo) / (hi - lo)
        fill.Size = UDim2.new(a, 0, 1, 0)
        handle.Position = UDim2.new(a, 0, 0.5, 0)
        lbl.Text = label .. ": " .. string.format(fmt or "%d", cfg[key])
    end
    local drag = false
    local function set(x)
        local a = math.clamp((x - track.AbsolutePosition.X) / track.AbsoluteSize.X, 0, 1)
        cfg[key] = lo + (hi - lo) * a; r()
    end
    track.InputBegan:Connect(function(i) if i.UserInputType == Enum.UserInputType.MouseButton1 then drag = true; set(i.Position.X) end end)
    conn(UIS.InputChanged:Connect(function(i) if drag and i.UserInputType == Enum.UserInputType.MouseMovement then set(i.Position.X) end end))
    conn(UIS.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 and drag then
            drag = false
            if cfg.autoSave then save() end -- only on release, not every pixel of drag
        end
    end))
    r(); refreshers[#refreshers + 1] = r
end

-- cycles an index-valued option (e.g. hitbox part) through a fixed list of labels
-- "carousel chip" cycle control: a glowing pill with the current option's name front and center, tiny
-- arrow buttons either side, and a row of dot indicators underneath showing position among the options.
-- Changing selection crossfades+slides the text in the direction of travel and gives the pill and the
-- dot a quick flash/pop -- a lot more going on than a flat "‹ text ›" button, on purpose.
local function cycle(page, label, key, options)
    local f = row(page, 46); f.BackgroundTransparency = 1
    searchableRows[#searchableRows + 1] = { frame = f, text = label:lower() }
    mk("TextLabel", { Size = UDim2.new(0.42, -10, 0, 20), Position = UDim2.fromOffset(10, 0), BackgroundTransparency = 1,
        Text = label, Font = Enum.Font.Gotham, TextSize = 14, TextColor3 = Color3.new(1, 1, 1), TextXAlignment = Enum.TextXAlignment.Left,
        TextStrokeTransparency = 0.5, TextStrokeColor3 = Color3.new(0, 0, 0) }, f)

    local pill = mk("Frame", { Size = UDim2.new(0.58, -10, 0, 26), Position = UDim2.new(0.42, 0, 0, 0),
        BackgroundColor3 = Color3.fromRGB(14, 15, 20), BackgroundTransparency = 0.25, BorderSizePixel = 0 }, f)
    mk("UICorner", { CornerRadius = UDim.new(1, 0) }, pill)
    local pillStroke = mk("UIStroke", { Thickness = 1.2, Transparency = 0.35, Color = ACCENT }, pill)
    mk("UIGradient", { Color = ColorSequence.new(Color3.fromRGB(45, 80, 130), Color3.fromRGB(14, 15, 20)), Rotation = 90,
        Transparency = NumberSequence.new(0.4) }, pill)

    local leftBtn = mk("TextButton", { Size = UDim2.fromOffset(22, 22), Position = UDim2.fromOffset(2, 2),
        BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 14, TextColor3 = Color3.fromRGB(210, 212, 222), Text = "\226\128\185" }, pill)
    local rightBtn = mk("TextButton", { Size = UDim2.fromOffset(22, 22), Position = UDim2.new(1, -24, 0, 2),
        BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 14, TextColor3 = Color3.fromRGB(210, 212, 222), Text = "\226\128\186" }, pill)
    local disp = mk("TextLabel", { Size = UDim2.new(1, -52, 1, 0), Position = UDim2.fromOffset(26, 0), BackgroundTransparency = 1,
        Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = Color3.new(1, 1, 1), TextXAlignment = Enum.TextXAlignment.Center,
        TextStrokeTransparency = 0.6, TextStrokeColor3 = Color3.new(0, 0, 0), TextScaled = true }, pill)
    mk("UITextSizeConstraint", { MaxTextSize = 13, MinTextSize = 8 }, disp)

    -- dot indicators under the pill, one per option, so you can see at a glance how many choices there are
    local dotsRow = mk("Frame", { Size = UDim2.new(0.58, -10, 0, 10), Position = UDim2.new(0.42, 0, 0, 30),
        BackgroundTransparency = 1 }, f)
    local dotsLayout = mk("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, HorizontalAlignment = Enum.HorizontalAlignment.Center,
        Padding = UDim.new(0, 5), VerticalAlignment = Enum.VerticalAlignment.Center }, dotsRow)
    local dots = {}
    for i = 1, #options do
        local d = mk("Frame", { Size = UDim2.fromOffset(5, 5), BackgroundColor3 = Color3.fromRGB(120, 122, 134), BorderSizePixel = 0 }, dotsRow)
        mk("UICorner", { CornerRadius = UDim.new(1, 0) }, d)
        dots[i] = d
    end

    local function r(animated, dir)
        local text = options[cfg[key]]
        local function apply()
            disp.Text = text
            for i, d in ipairs(dots) do
                local on = i == cfg[key]
                TweenService:Create(d, TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
                    { Size = on and UDim2.fromOffset(14, 5) or UDim2.fromOffset(5, 5),
                      BackgroundColor3 = on and ACCENT or Color3.fromRGB(120, 122, 134) }):Play()
            end
        end
        if animated then
            local slide = (dir or 1) * 14
            TweenService:Create(disp, TweenInfo.new(0.08), { TextTransparency = 1, Position = UDim2.fromOffset(26 + slide, 0) }):Play()
            -- quick pill flash so the whole control reacts, not just the text
            TweenService:Create(pillStroke, TweenInfo.new(0.08), { Transparency = 0 }):Play()
            task.delay(0.08, function()
                if not (disp and disp.Parent) then return end
                apply()
                disp.Position = UDim2.fromOffset(26 - slide, 0)
                TweenService:Create(disp, TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
                    { TextTransparency = 0, Position = UDim2.fromOffset(26, 0) }):Play()
                TweenService:Create(pillStroke, TweenInfo.new(0.3), { Transparency = 0.35 }):Play()
            end)
        else
            apply()
        end
    end
    local function advance(dir)
        cfg[key] = ((cfg[key] - 1 + dir) % #options) + 1
        r(true, dir)
        if cfg.autoSave then save() end
    end
    local function arrowPunch(b)
        local s = mk("UIScale", { Scale = 1 }, b)
        TweenService:Create(s, TweenInfo.new(0.05), { Scale = 0.75 }):Play()
        task.delay(0.05, function() if s and s.Parent then TweenService:Create(s, TweenInfo.new(0.15, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play() end end)
    end
    leftBtn.MouseButton1Click:Connect(function() arrowPunch(leftBtn); advance(-1) end)
    rightBtn.MouseButton1Click:Connect(function() arrowPunch(rightBtn); advance(1) end)
    leftBtn.MouseEnter:Connect(function() TweenService:Create(leftBtn, TweenInfo.new(0.1), { TextColor3 = ACCENT }):Play() end)
    leftBtn.MouseLeave:Connect(function() TweenService:Create(leftBtn, TweenInfo.new(0.1), { TextColor3 = Color3.fromRGB(210, 212, 222) }):Play() end)
    rightBtn.MouseEnter:Connect(function() TweenService:Create(rightBtn, TweenInfo.new(0.1), { TextColor3 = ACCENT }):Play() end)
    rightBtn.MouseLeave:Connect(function() TweenService:Create(rightBtn, TweenInfo.new(0.1), { TextColor3 = Color3.fromRGB(210, 212, 222) }):Play() end)
    -- tapping the center text also advances (a separate invisible button so it doesn't double-fire
    -- together with the arrow buttons, which sit on top of the same pill)
    local centerBtn = mk("TextButton", { Size = UDim2.new(1, -52, 1, 0), Position = UDim2.fromOffset(26, 0),
        BackgroundTransparency = 1, Text = "", ZIndex = 1 }, pill)
    centerBtn.MouseButton1Click:Connect(function() advance(1) end)

    -- slow idle glow breathing on the pill stroke so it doesn't look static between interactions
    task.spawn(function()
        while pill and pill.Parent and alive do
            pauseWhileMenuClosed()
            TweenService:Create(pillStroke, TweenInfo.new(1.8, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Transparency = 0.15 }):Play()
            task.wait(1.8)
            if not (pill and pill.Parent and alive) then break end
            TweenService:Create(pillStroke, TweenInfo.new(1.8, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Transparency = 0.35 }):Play()
            task.wait(1.8)
        end
    end)

    r(); refreshers[#refreshers + 1] = r
end

local function sectionLabel(page, text)
    local f = mk("Frame", { Size = UDim2.new(1, 0, 0, 22), BackgroundTransparency = 1 }, page)
    local bar = mk("Frame", { Size = UDim2.fromOffset(3, 0), Position = UDim2.fromOffset(0, 11), AnchorPoint = Vector2.new(0, 0.5),
        BackgroundColor3 = ACCENT, BorderSizePixel = 0 }, f)
    -- the accent bar grows in from zero height instead of popping straight in at full size -- a tiny
    -- "section just loaded" beat that costs nothing once it settles
    TweenService:Create(bar, TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Size = UDim2.fromOffset(3, 14) }):Play()
    local lbl = mk("TextLabel", { Size = UDim2.new(1, -10, 1, 0), Position = UDim2.fromOffset(10, 0), BackgroundTransparency = 1,
        Text = text, Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = Color3.fromRGB(180, 183, 196), TextXAlignment = Enum.TextXAlignment.Left }, f)
    lbl.TextTransparency = 1
    TweenService:Create(lbl, TweenInfo.new(0.25), { TextTransparency = 0 }):Play()
end

local function button(page, label, fn, danger)
    local accentC = danger and Color3.fromRGB(235, 90, 90) or ACCENT
    local b = mk("TextButton", { Size = UDim2.new(1, 0, 0, 32), BackgroundColor3 = PANEL, BackgroundTransparency = ROW_T, BorderSizePixel = 0,
        Text = label, Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = danger and accentC or Color3.new(1, 1, 1) }, page)
    mk("UICorner", { CornerRadius = UDim.new(0, 8) }, b)
    local stroke = mk("UIStroke", { Thickness = 1, Transparency = 0.6, Color = accentC }, b)
    local bScale = mk("UIScale", { Scale = 1 }, b)
    b.MouseEnter:Connect(function()
        TweenService:Create(b, TweenInfo.new(0.12), { BackgroundTransparency = math.max(ROW_T - 0.15, 0) }):Play()
        TweenService:Create(stroke, TweenInfo.new(0.12), { Transparency = 0.1, Thickness = 1.3 }):Play()
    end)
    b.MouseLeave:Connect(function()
        TweenService:Create(b, TweenInfo.new(0.12), { BackgroundTransparency = ROW_T }):Play()
        TweenService:Create(stroke, TweenInfo.new(0.12), { Transparency = 0.6, Thickness = 1 }):Play()
    end)
    b.MouseButton1Click:Connect(function()
        -- quick press-punch so clicking a button reads as an action, not just a color flash
        TweenService:Create(bScale, TweenInfo.new(0.06), { Scale = 0.96 }):Play()
        task.delay(0.06, function() if bScale and bScale.Parent then TweenService:Create(bScale, TweenInfo.new(0.12, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play() end end)
        fn()
    end)
end

local pCombat, pVisuals, pWorld, pSkins, pConfig = newPage("Combat"), newPage("Visuals"), newPage("World"), newPage("Skins"), newPage("Config")

-- two side-by-side cards (own layout, own names) so Combat reads like a real dashboard, not one long list
local combatRow = mk("Frame", { Size = UDim2.new(1, 0, 0, 0), BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y }, pCombat)
mk("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 10), VerticalAlignment = Enum.VerticalAlignment.Top }, combatRow)
local colA = mk("Frame", { Size = UDim2.new(0.5, -5, 0, 0), BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y }, combatRow)
mk("UIListLayout", { Padding = UDim.new(0, 8) }, colA)
local colB = mk("Frame", { Size = UDim2.new(0.5, -5, 0, 0), BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y }, combatRow)
mk("UIListLayout", { Padding = UDim.new(0, 8) }, colB)

sectionLabel(colA, "AIMBOT")
toggle(colA, "Aimbot enabled", "aim"); toggle(colA, "Hold to aim (off = always on)", "aimHold")
toggle(colA, "Visibility check", "visCheck"); toggle(colA, "Show FOV circle", "showFov")
cycle(colA, "Aim key", "aimKeyIdx", AIM_KEYS)
cycle(colA, "Hitbox", "partIdx", PARTS)
cycle(colA, "Curve", "curveIdx", CURVES)
slider(colA, "FOV radius", "fov", 20, 500)
slider(colA, "Smoothing", "smooth", 0.02, 1, "%.2f")
slider(colA, "Hit chance", "hitChance", 10, 100)
toggle(colA, "Prediction", "predict")
slider(colA, "Predict time (s)", "predictTime", 0.02, 0.4, "%.2f")

sectionLabel(colB, "TRIGGERBOT")
toggle(colB, "Triggerbot enabled", "trigger")
toggle(colB, "Only while aiming", "triggerScope")
slider(colB, "Reaction time (ms)", "triggerReact", 0, 400)
slider(colB, "Trigger radius (px)", "triggerFov", 2, 30)

sectionLabel(colB, "RAPID FIRE")
toggle(colB, "Rapid Fire", "rapid")
slider(colB, "Clicks / sec", "rapidCps", 1, 30)
mk("TextLabel", { Size = UDim2.new(1, 0, 0, 34), BackgroundTransparency = 1, TextWrapped = true,
    Text = "triggerbot and rapid fire need an executor with mouse1click/mouse1press.",
    Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Color3.fromRGB(190, 192, 202), TextXAlignment = Enum.TextXAlignment.Left }, colB)

sectionLabel(pVisuals, "ESP")
toggle(pVisuals, "ESP enabled", "esp"); toggle(pVisuals, "Box", "box"); toggle(pVisuals, "Skeleton", "skeleton"); toggle(pVisuals, "Name", "name")
toggle(pVisuals, "Health bar", "health"); toggle(pVisuals, "Distance", "dist"); toggle(pVisuals, "Tracers", "tracers")
toggle(pVisuals, "Classic red/green colors", "classicColors")
cycle(pVisuals, "Box style", "boxStyleIdx", BOX_STYLES)
toggle(pVisuals, "Filled box (chams)", "chamsFill")

sectionLabel(pVisuals, "SKELETON")
cycle(pVisuals, "Skeleton color", "boneColorIdx", BONE_COLORS)
toggle(pVisuals, "Joint dots", "jointDots"); toggle(pVisuals, "Outlined bones (glow)", "boneGlow")
toggle(pVisuals, "Head scanner ring", "headScanner"); toggle(pVisuals, "Distance fade", "distFade")

sectionLabel(pVisuals, "EXTRAS")
toggle(pVisuals, "Off-screen arrows", "offscreenArrows")
toggle(pVisuals, "Radar (bottom-left)", "radar")
toggle(pVisuals, "Watermark HUD (fps/targets)", "watermark")

sectionLabel(pWorld, "MOVEMENT")
toggle(pWorld, "Speed hack", "speedHack")
slider(pWorld, "Walk speed", "speedVal", 16, 200)
toggle(pWorld, "Jump hack", "jumpHack")
slider(pWorld, "Jump power", "jumpVal", 50, 300)
toggle(pWorld, "Auto bhop", "autoBhop")
toggle(pWorld, "Noclip", "noclip")
toggle(pWorld, "Fly (WASD + Space/Ctrl)", "fly")
slider(pWorld, "Fly speed", "flySpeed", 10, 300)
sectionLabel(pWorld, "FILTERS")
toggle(pWorld, "Team check", "teamCheck")
slider(pWorld, "Max ESP distance", "maxDist", 100, 5000)
sectionLabel(pWorld, "PERFORMANCE")
slider(pWorld, "ESP update rate (Hz)", "espRate", 10, 60)
slider(pWorld, "Max ESP targets (0 = all)", "maxTargets", 0, 40)
mk("TextLabel", { Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1, TextWrapped = true,
    Text = "lower these if the server is packed with players and you get lag -- aim/trigger stay full speed either way.",
    Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Color3.fromRGB(190, 192, 202), TextXAlignment = Enum.TextXAlignment.Left }, pWorld)

-- small vector icon per weapon category, built from plain Frames (no image assets needed) so each
-- category header has a silhouette that matches what it is instead of just a colored chevron
local function categoryIcon(parent, cat, color)
    local icon = mk("Frame", { Size = UDim2.fromOffset(16, 16), BackgroundTransparency = 1 }, parent)
    local function bar(w, h, rot, px, py, c)
        local b = mk("Frame", { Size = UDim2.fromOffset(w, h), Position = UDim2.fromOffset(px, py),
            Rotation = rot or 0, BackgroundColor3 = c or color, BorderSizePixel = 0 }, icon)
        mk("UICorner", { CornerRadius = UDim.new(1, 0) }, b)
        return b
    end
    if cat == "Primary" then
        bar(14, 2.5, 0, 1, 7); bar(5, 2.5, 90, 10, 3) -- long barrel + grip
    elseif cat == "Secondary" then
        bar(9, 2.5, 0, 3, 7); bar(4, 2.5, 70, 4, 7) -- short barrel + angled grip
    elseif cat == "Sniper" then
        bar(15, 1.5, 0, 0, 7)
        local scope = mk("Frame", { Size = UDim2.fromOffset(6, 6), Position = UDim2.fromOffset(9, 3), BackgroundTransparency = 1 }, icon)
        mk("UIStroke", { Thickness = 1.5, Color = color }, scope); mk("UICorner", { CornerRadius = UDim.new(1, 0) }, scope)
    elseif cat == "Shotgun" then
        bar(14, 4, 0, 1, 6)
        bar(1.3, 4, 0, 4, 6, Color3.fromRGB(10, 11, 15)); bar(1.3, 4, 0, 7, 6, Color3.fromRGB(10, 11, 15)); bar(1.3, 4, 0, 10, 6, Color3.fromRGB(10, 11, 15)) -- pump ridges
    elseif cat == "Melee" then
        bar(14, 2, 45, 1, 7) -- angled blade
    else -- Other: generic ring
        local ring = mk("Frame", { Size = UDim2.fromOffset(12, 12), Position = UDim2.fromOffset(2, 2), BackgroundTransparency = 1 }, icon)
        mk("UIStroke", { Thickness = 1.5, Color = color }, ring); mk("UICorner", { CornerRadius = UDim.new(1, 0) }, ring)
    end
    return icon
end

sectionLabel(pSkins, "SKIN & WEAPON UNLOCKER")
local rivalsReadyMsg = mk("TextLabel", { Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1, Visible = false,
    Text = "Rivals detected -- ready.", Font = Enum.Font.GothamMedium, TextSize = 13,
    TextColor3 = Color3.fromRGB(90, 210, 140), TextXAlignment = Enum.TextXAlignment.Left }, pSkins)
local notRivalsMsg = mk("TextLabel", { Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1, Visible = true,
    Text = "Not in Rivals -- checking... this tab lights up automatically once you're in a match.",
    Font = Enum.Font.GothamMedium, TextSize = 13, TextWrapped = true,
    TextColor3 = Color3.fromRGB(235, 90, 90), TextXAlignment = Enum.TextXAlignment.Left }, pSkins)

local skinsBody = mk("Frame", { Size = UDim2.new(1, 0, 0, 0), BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y, Visible = false }, pSkins)
mk("UIListLayout", { Padding = UDim.new(0, 8) }, skinsBody)
do
    button(skinsBody, "Unlock all skins + weapons", function()
        local swapped, folders, vms, remoteCount, attempts = applyAllSkins()
        watchViewmodelsForAutoSkin() -- Weapons folder exists now if it didn't before -- start watching it
        toast(swapped .. " skin(s) swapped -- " .. attempts .. " remote(s) tried")
    end)
    toggle(skinsBody, "Auto-unlock on join/respawn/switch", "autoSkin")
    mk("TextLabel", { Size = UDim2.new(1, 0, 0, 28), BackgroundTransparency = 1, TextWrapped = true,
        Text = "with this on, every weapon you equip gets skinned the moment it loads in -- not just whatever you were holding when you hit the button above.",
        Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Color3.fromRGB(190, 192, 202),
        TextXAlignment = Enum.TextXAlignment.Left }, skinsBody)

    sectionLabel(skinsBody, "BROWSE BY CATEGORY")
    local browser = mk("Frame", { Size = UDim2.new(1, 0, 0, 0), BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y }, skinsBody)
    mk("UIListLayout", { Padding = UDim.new(0, 6) }, browser)

    local catState = {} -- name -> expanded bool, remembered across rebuilds
    local function buildSkinBrowser()
        browser:ClearAllChildren()
        mk("UIListLayout", { Padding = UDim.new(0, 6) }, browser)
        local folders, vms, remotes = findSkinFolders(), findViewmodels(), findSkinRemotes()
        local models = collectSkinModels(folders)
        print("[Lil Cheat] skin case folders:"); for _, f in ipairs(folders) do print("  - " .. f:GetFullName()) end
        print("[Lil Cheat] individual skins found:"); for _, m in ipairs(models) do print("  - " .. m:GetFullName()) end
        print("[Lil Cheat] viewmodel containers:"); for _, v in ipairs(vms) do print("  - " .. v:GetFullName()) end
        print("[Lil Cheat] unlock-ish remotes:"); for _, r in ipairs(remotes) do print("  - " .. r:GetFullName()) end
        toast(#folders .. " case(s), " .. #models .. " skin(s), " .. #vms .. " weapon(s)")

        -- each row is one individual skin now (not one row per case folder) -- the case folders
        -- (Spooky Skin Case, Skin Case 2, etc.) just group a bunch of unrelated weapons' skins
        -- together, so the weapon category has to come from the skin's OWN name, not its case's
        local grouped = {}
        for _, m in ipairs(models) do
            local cat = categorize(m.Name)
            grouped[cat] = grouped[cat] or {}
            table.insert(grouped[cat], m)
        end
        if #models == 0 then
            mk("TextLabel", { Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1, TextWrapped = true,
                Text = "nothing found yet -- open a match in Rivals first, then hit Scan again.",
                Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Color3.fromRGB(190, 192, 202),
                TextXAlignment = Enum.TextXAlignment.Left }, browser)
        end
        local catOrder = { "Primary", "Secondary", "Sniper", "Shotgun", "Melee", "Other" }
        local rowDelay = 0
        for _, cat in ipairs(catOrder) do
            local items = grouped[cat]
            if items and #items > 0 then
                if catState[cat] == nil then catState[cat] = true end
                local head = mk("TextButton", { Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = ROW,
                    BackgroundTransparency = ROW_T, BorderSizePixel = 0, Text = "" }, browser)
                mk("UICorner", { CornerRadius = UDim.new(0, 8) }, head); hoverable(head)
                categoryIcon(head, cat, CATEGORY_COLORS[cat] or ACCENT).Position = UDim2.fromOffset(8, 7)
                local chevron = mk("TextLabel", { Size = UDim2.fromOffset(16, 30), Position = UDim2.fromOffset(30, 0),
                    BackgroundTransparency = 1, Text = "\226\150\184", Font = Enum.Font.GothamBold, TextSize = 12,
                    TextColor3 = CATEGORY_COLORS[cat] or ACCENT }, head)
                mk("TextLabel", { Size = UDim2.new(1, -112, 1, 0), Position = UDim2.fromOffset(50, 0), BackgroundTransparency = 1,
                    Text = cat .. "  (" .. #items .. ")", Font = Enum.Font.GothamMedium, TextSize = 13,
                    TextColor3 = Color3.new(1, 1, 1), TextXAlignment = Enum.TextXAlignment.Left }, head)

                local list = mk("Frame", { Size = UDim2.new(1, 0, 0, 0), BackgroundTransparency = 1,
                    AutomaticSize = Enum.AutomaticSize.Y, Visible = catState[cat] }, browser)
                mk("UIListLayout", { Padding = UDim.new(0, 4) }, list)
                mk("UIPadding", { PaddingLeft = UDim.new(0, 14) }, list)
                chevron.Rotation = catState[cat] and 90 or 0

                head.MouseButton1Click:Connect(function()
                    catState[cat] = not catState[cat]
                    list.Visible = catState[cat]
                    TweenService:Create(chevron, TweenInfo.new(0.15), { Rotation = catState[cat] and 90 or 0 }):Play()
                end)

                for _, model in ipairs(items) do
                    local item = mk("Frame", { Size = UDim2.new(1, 0, 0, 28), BackgroundColor3 = ROW,
                        BackgroundTransparency = 1, BorderSizePixel = 0 }, list) -- starts invisible, cascades in below
                    mk("UICorner", { CornerRadius = UDim.new(0, 7) }, item); hoverable(item, ROW_T)
                    mk("TextLabel", { Size = UDim2.new(1, -80, 1, 0), Position = UDim2.fromOffset(10, 0), BackgroundTransparency = 1,
                        Text = model.Name, Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = Color3.fromRGB(220, 222, 230),
                        TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd }, item)
                    local eq = mk("TextButton", { Size = UDim2.fromOffset(64, 20), Position = UDim2.new(1, -70, 0.5, -10),
                        BackgroundColor3 = ACCENT, BackgroundTransparency = 0.1, Font = Enum.Font.GothamMedium, TextSize = 11,
                        TextColor3 = Color3.new(1, 1, 1), Text = "Equip" }, item)
                    mk("UICorner", { CornerRadius = UDim.new(0, 5) }, eq)
                    eq.MouseButton1Click:Connect(function()
                        local ok = equipOneSkin(model)
                        toast(ok and ("Equipped " .. model.Name) or ("No match for " .. model.Name))
                    end)
                    -- cascade the row in instead of popping it straight to full opacity -- staggered per row
                    task.delay(rowDelay, function()
                        if item and item.Parent then TweenService:Create(item, TweenInfo.new(0.18), { BackgroundTransparency = ROW_T }):Play() end
                    end)
                    rowDelay = rowDelay + 0.03
                end
            end
        end
    end
    button(skinsBody, "Scan + browse skins", buildSkinBrowser)

    mk("TextLabel", { Size = UDim2.new(1, 0, 0, 90), BackgroundTransparency = 1, TextWrapped = true,
        Text = "real technique, same as the public Rivals skin changers: clones a skin model out of the game's " ..
               "own skin folder and swaps it into the viewmodel, client-side -- no remote needed for that part. " ..
               "it finds the folders by name-guessing since I don't have Rivals' exact internal names memorized; " ..
               "hit Scan and send me what it prints in console if nothing shows up in the browser, and I'll " ..
               "hardcode the exact paths instead of guessing.",
        Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Color3.fromRGB(190, 192, 202), TextXAlignment = Enum.TextXAlignment.Left }, skinsBody)

    -- reacts live to gameState changes instead of being frozen at whatever the very first detection
    -- attempt returned -- this is the actual fix for "I'm in Rivals and it still says I'm not"
    local autoScanned = false
    onRivalsChange(function(isRivals)
        rivalsReadyMsg.Visible = isRivals
        notRivalsMsg.Visible = not isRivals
        notRivalsMsg.Text = isRivals and "" or "Not in Rivals -- this tab only works there."
        skinsBody.Visible = isRivals
        if isRivals and not autoScanned then
            autoScanned = true
            task.spawn(buildSkinBrowser) -- scan automatically the moment Rivals is detected, no manual click needed
            task.spawn(watchViewmodelsForAutoSkin)
        end
    end)
    -- the very first detection may already have landed before this listener was registered (fast path,
    -- GetProductInfo answered immediately) -- sync the UI to whatever the current state already is
    if gameState.checked then
        rivalsReadyMsg.Visible = gameState.isRivals; notRivalsMsg.Visible = not gameState.isRivals; skinsBody.Visible = gameState.isRivals
        if gameState.isRivals then autoScanned = true; task.spawn(buildSkinBrowser) end
    else
        notRivalsMsg.Text = "Checking which game you're in..."
    end
end

local autoSkinDone = false
conn(RunService.Heartbeat:Connect(function()
    if gameState.isRivals and cfg.autoSkin and not autoSkinDone and LP.Character then
        autoSkinDone = true
        task.wait(2) -- let the game's own equip logic settle first
        applyAllSkins()
    end
    if cfg.autoSkin and LP.Character == nil then autoSkinDone = false end
    -- the Weapons folder may not exist yet the moment Rivals is detected (no weapon equipped yet) --
    -- keep retrying here every heartbeat until it shows up; watchViewmodelsForAutoSkin no-ops instantly
    -- once it's already connected, so this is cheap
    if gameState.isRivals then pcall(watchViewmodelsForAutoSkin) end
end))

-- 3 named profile slots instead of a single file -- save() with no args always targets whichever slot
-- is currently selected (so autoSave quietly keeps the active profile up to date), load() reads it back.
-- a profile that was never saved falls back to the old single CFG_FILE once, so nobody loses the config
-- they already had from before profiles existed.
function save(n)
    n = n or cfg.activeProfileIdx
    if writefile then pcall(writefile, profilePath(n), HttpService:JSONEncode(cfg)) end
    toast("Saved profile " .. n)
end
function load(n)
    n = n or cfg.activeProfileIdx
    if not (isfile and readfile) then return end
    local path = isfile(profilePath(n)) and profilePath(n) or (isfile(CFG_FILE) and CFG_FILE or nil)
    if not path then toast("No saved config for profile " .. n); return end
    local ok, d = pcall(function() return HttpService:JSONDecode(readfile(path)) end)
    if ok and type(d) == "table" then
        for k, v in pairs(d) do if cfg[k] ~= nil and type(cfg[k]) == type(v) then cfg[k] = v end end
        for _, r in ipairs(refreshers) do pcall(r) end
        toast("Loaded profile " .. n)
    else
        toast("Profile " .. n .. " is corrupt or unreadable")
    end
end
local function unload()
    alive = false
    for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
    -- each kill(o) wrapped individually: one malformed/already-gone entry used to be able to throw and
    -- abort the rest of unload() right here, which meant everything AFTER this line (gui:Destroy, the
    -- render-step unbind, movement cleanup) silently never ran on that re-run -- leftover UI/Drawing
    -- objects and a still-bound render step from the OLD copy, stacking up every time the script got
    -- re-executed without rejoining. That's the real "works a second then craters to 0 fps" bug.
    for _, o in pairs(objs) do pcall(kill, o) end
    pcall(function() fovCircle:Remove() end)
    pcall(function() radarBg:Remove() end); pcall(function() radarBorder:Remove() end)
    pcall(function() radarFwd:Remove() end); pcall(function() radarCenterDot:Remove() end)
    pcall(function() watermark:Remove() end)
    pcall(function() RunService:UnbindFromRenderStep("RSLilCheatAimCam") end)
    pcall(function() gui:Destroy() end)
    -- leave the character in a clean, un-cheated state -- no stuck speed/jump/flight/noclip after unload
    pcall(teardownFly)
    pcall(function()
        local c = LP.Character
        if not c then return end
        for _, p in ipairs(c:GetDescendants()) do if p:IsA("BasePart") then p.CanCollide = true end end
        local hum = c:FindFirstChildOfClass("Humanoid")
        if hum then hum.WalkSpeed = 16; hum.JumpPower = 50 end
    end)
    env.__RS_UNLOAD = nil
end
sectionLabel(pConfig, "DIAGNOSTICS")
mk("TextLabel", { Size = UDim2.new(1, 0, 0, 36), BackgroundTransparency = 1, TextWrapped = true,
    Text = "Background photo: " .. bgLoadStatus .. (bgLoadStatus == "ok" and " -- loaded fine, it's just dim under the UI." or " -- your executor is blocking/failing one of the file functions this needs. Send me this exact line."),
    Font = Enum.Font.GothamMedium, TextSize = 12,
    TextColor3 = bgLoadStatus == "ok" and Color3.fromRGB(120, 220, 150) or Color3.fromRGB(255, 120, 120),
    TextXAlignment = Enum.TextXAlignment.Left }, pConfig)
sectionLabel(pConfig, "PERSISTENCE")
cycle(pConfig, "Active profile", "activeProfileIdx", PROFILES)
toggle(pConfig, "Auto-save on change", "autoSave")
button(pConfig, "Save to active profile", function() save() end)
button(pConfig, "Load active profile", function() load() end)
mk("TextLabel", { Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1, TextWrapped = true,
    Text = "3 independent slots -- switch the cycle above, then save/load that slot. Autosave (below) always targets whichever slot is active.",
    Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Color3.fromRGB(190, 192, 202), TextXAlignment = Enum.TextXAlignment.Left }, pConfig)
button(pConfig, "Unload", unload, true)
env.__RS_UNLOAD = unload

pcall(setActiveTab, "Combat")
load()

-- live search: filters every toggle/slider/cycle row by its label; only the active page is visible anyway
searchBox:GetPropertyChangedSignal("Text"):Connect(function()
    local q = searchBox.Text:lower()
    for _, r in ipairs(searchableRows) do
        r.frame.Visible = (q == "" or r.text:find(q, 1, true) ~= nil)
    end
end)

-- openMenu/closeMenu and the Insert keybind are now wired up much earlier (right after the background
-- photo block, before the sidebar/tabs/pages exist) -- see the comment up there for why.
