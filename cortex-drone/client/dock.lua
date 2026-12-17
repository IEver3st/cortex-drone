local C = Config
local DC = DroneClient
local N = DroneDockRig
local T = DronePerchRig

DroneDock = {}
local K = DroneDock

local HINGE = 1.0
local OPEN_RANGE = 28.0
local RANGE_SLACK = 4.0
local FORCE_HOLD = 6000

local docks = {}
local moving = false

local function ease(t)
    t = math.min(1.0, math.max(0.0, t))
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
end

local function hashes(names)
    local out = {}
    for key, name in pairs(names) do out[key] = joaat(name) end
    return out
end

local function fix(obj, d, x, y, z, hinge)
    local h = math.rad(d.heading)
    local c, s = math.cos(h), math.sin(h)
    AttachEntityToEntity(obj, d.veh, 0, d.x + x * c - y * s, d.y + x * s + y * c, d.z + z, 0.0, hinge * HINGE, d.heading,
        false, false, d.solid == true, false, 2, true)
end

local clamshell = { rig = N, models = hashes(N.models), parts = 7 }

local function clamshellPose(u)
    local arm = N.armClosed + (N.armOpen - N.armClosed) * ease(u / N.armLead)
    local lid = N.lidOpen * ease((u - N.lidLag) / (1.0 - N.lidLag))
    return arm, lid
end

function clamshell.padTop()
    return N.padTop
end

function clamshell.build(d, add)
    local m = clamshell.models
    d.base, d.lidLeft, d.lidRight = add(m.base), add(m.lidLeft), add(m.lidRight)
    d.arms = {}
    for i = 1, 4 do d.arms[i] = add(m.arm) end
end

function clamshell.apply(d)
    local arm, lid = clamshellPose(d.u)
    local a = math.rad(arm)
    local px, pz = N.pivot.x + N.arm * math.cos(a), N.pivot.z + N.arm * math.sin(a)
    fix(d.lidRight, d, px, 0.0, pz, lid)
    fix(d.lidLeft, d, -px, 0.0, pz, -lid)
    fix(d.arms[1], d, N.pivot.x, N.pivot.y, N.pivot.z, -arm)
    fix(d.arms[2], d, N.pivot.x, -N.pivot.y, N.pivot.z, -arm)
    fix(d.arms[3], d, -N.pivot.x, N.pivot.y, N.pivot.z, arm + 180.0)
    fix(d.arms[4], d, -N.pivot.x, -N.pivot.y, N.pivot.z, arm + 180.0)
end

local tower = { rig = T, models = hashes(T.models), parts = 8 }

local function towerPose(u)
    local door = T.doorOpen * ease(u / T.doorEnd)
    local theta = T.thetaDown + (T.thetaUp - T.thetaDown) * ease((u - T.liftStart) / (1.0 - T.liftStart))
    return door, theta
end

function tower.padTop(u)
    local _, theta = towerPose(u)
    return T.pin + 2.0 * T.link * math.sin(math.rad(theta)) + T.deck
end

function tower.build(d, add)
    local m = tower.models
    d.base, d.doorLeft, d.doorRight, d.deck = add(m.base), add(m.doorLeft), add(m.doorRight), add(m.deck)
    d.links = { add(m.linkA), add(m.linkB), add(m.linkA), add(m.linkB) }
end

function tower.apply(d)
    local door, theta = towerPose(d.u)
    local rise = T.link * math.sin(math.rad(theta))
    fix(d.doorRight, d, T.hinge.x, 0.0, T.hinge.z, door)
    fix(d.doorLeft, d, -T.hinge.x, 0.0, T.hinge.z, -door)
    fix(d.deck, d, 0.0, 0.0, T.pin + 2.0 * rise + T.deck, 0.0)
    for stage = 0, 1 do
        local z = T.pin + (stage + 0.5) * rise
        fix(d.links[stage * 2 + 1], d, 0.0, 0.0, z, -theta)
        fix(d.links[stage * 2 + 2], d, 0.0, 0.0, z, theta)
    end
    if DroneCarrier and DroneCarrier.reseat then DroneCarrier.reseat(d.veh) end
end

local styles = { clamshell = clamshell, tower = tower }

local function styleOf(cfg)
    return styles[cfg.dock.style] or clamshell
end

local function loadModels(style)
    for _, hash in pairs(style.models) do
        if not IsModelInCdimage(hash) then return false end
        RequestModel(hash)
    end
    local deadline = GetGameTimer() + 3000
    while GetGameTimer() < deadline do
        local ready = true
        for _, hash in pairs(style.models) do
            if not HasModelLoaded(hash) then ready = false end
        end
        if ready then return true end
        Wait(25)
    end
    return false
end

local function spawn(hash, at)
    local obj = CreateObjectNoOffset(hash, at.x, at.y, at.z, false, false, false)
    if not obj or obj == 0 then return nil end
    SetEntityAsMissionEntity(obj, true, true)
    SetEntityCollision(obj, false, false)
    SetEntityInvincible(obj, true)
    return obj
end

local function remove(veh)
    local d = docks[veh]
    docks[veh] = nil
    if not d then return end
    for _, obj in ipairs(d.all) do
        if DoesEntityExist(obj) then
            DetachEntity(obj, false, false)
            DeleteEntity(obj)
        end
    end
end

local function solidify(d)
    local want = d.u == d.target
    if d.solid == want then return end
    d.solid = want
    for _, obj in ipairs(d.all) do
        if DoesEntityExist(obj) then SetEntityCollision(obj, want, true) end
    end
    fix(d.base, d, 0.0, 0.0, 0.0, 0.0)
    d.style.apply(d)
end

local function click(d)
    local sound = C.sounds and C.sounds.latch
    if sound then PlaySoundFromEntity(-1, sound.name, d.base, sound.set, false, 0) end
end

local function run()
    if moving then return end
    moving = true
    CreateThread(function()
        local last = GetGameTimer()
        while moving do
            Wait(0)
            local now = GetGameTimer()
            local dt = math.min(0.1, (now - last) / 1000.0)
            last = now
            local busy = false
            for veh, d in pairs(docks) do
                if not DoesEntityExist(veh) or not DoesEntityExist(d.base) then
                    remove(veh)
                elseif d.u ~= d.target then
                    local from = d.u
                    if d.target > d.u then
                        d.u = math.min(d.target, d.u + dt / d.style.rig.openSeconds)
                    else
                        d.u = math.max(d.target, d.u - dt / d.style.rig.closeSeconds)
                    end
                    d.style.apply(d)
                    solidify(d)
                    if from == 0.0 or from == 1.0 or d.u == d.target then click(d) end
                    if d.u ~= d.target then busy = true end
                end
            end
            if not busy then moving = false end
        end
    end)
end

local function droneOf(veh, st)
    local s = DC.session
    if s and s.carrier and s.entity and DoesEntityExist(s.entity) and NetworkGetEntityIsNetworked(veh)
        and NetworkGetNetworkIdFromEntity(veh) == s.carrier then
        return s.entity
    end
    local net = st and tonumber(st.droneNet)
    if net and net > 0 and NetworkDoesEntityExistWithNetworkId(net) then
        local drone = NetworkGetEntityFromNetworkId(net)
        if drone and drone ~= 0 and DoesEntityExist(drone) then return drone end
    end
    return 0
end

function K.enabled(cfg)
    return cfg ~= nil and cfg.pad ~= nil and type(cfg.dock) == 'table' and cfg.dock.enabled ~= false
end

function K.lift(cfg, veh)
    if not K.enabled(cfg) then return 0.0 end
    local d = veh and docks[veh]
    return styleOf(cfg).padTop(d and d.u or 0.0)
end

function K.rise(cfg, veh)
    if not K.enabled(cfg) then return 0.0 end
    local style = styleOf(cfg)
    local d = veh and docks[veh]
    return style.padTop(1.0) - style.padTop(d and d.u or 0.0)
end

function K.rides(cfg)
    if not K.enabled(cfg) then return false end
    local style = styleOf(cfg)
    return style.padTop(1.0) ~= style.padTop(0.0)
end

function K.ensure(veh, cfg)
    if not K.enabled(cfg) then return nil end
    local style = styleOf(cfg)
    local d = docks[veh]
    if d then
        if d.style == style and DoesEntityExist(d.base) then return d end
        remove(veh)
    end
    if not loadModels(style) or not DoesEntityExist(veh) then return nil end
    local at = GetEntityCoords(veh)
    local p = cfg.pad
    d = {
        veh = veh, style = style, x = p.x + 0.0, y = p.y + 0.0, z = p.z + 0.0, heading = (p.heading or 0.0) + 0.0,
        u = 0.0, target = 0.0, force = 0, fresh = true, all = {},
    }
    style.build(d, function(hash)
        local obj = spawn(hash, at)
        if obj then d.all[#d.all + 1] = obj end
        return obj
    end)
    docks[veh] = d
    if #d.all < style.parts then
        remove(veh)
        return nil
    end
    fix(d.base, d, 0.0, 0.0, 0.0, 0.0)
    style.apply(d)
    return d
end

function K.update(veh, cfg, st)
    local d = docks[veh]
    if not d then return end
    local open = GetGameTimer() < d.force
    if not open and st and st.airborne == true and st.lost ~= true then
        local drone = droneOf(veh, st)
        if drone ~= 0 then
            local pad = GetOffsetFromEntityInWorldCoords(veh, d.x, d.y, d.z + d.style.padTop(d.u))
            local range = (cfg.dock.openRange or OPEN_RANGE) + (d.target == 1.0 and RANGE_SLACK or 0.0)
            open = #(GetEntityCoords(drone) - pad) <= range
        end
    end
    if d.hold then
        if GetGameTimer() < d.hold.till then open = d.hold.open else d.hold = nil end
    end
    d.target = open and 1.0 or 0.0
    if d.fresh then
        d.fresh = nil
        d.u = d.target
        d.style.apply(d)
    elseif d.u ~= d.target then
        run()
    end
    solidify(d)
end

function K.launch(veh, cfg)
    local d = docks[veh] or K.ensure(veh, cfg)
    if not d then return 0 end
    d.fresh = nil
    local wait = math.floor((1.0 - d.u) * d.style.rig.openSeconds * 1000.0)
    d.force = GetGameTimer() + wait + FORCE_HOLD
    d.target = 1.0
    solidify(d)
    if wait <= 0 then return 0 end
    run()
    return wait + 200
end

function K.ghost(veh, entity)
    local d = docks[veh]
    if not d or not DoesEntityExist(entity) then return end
    for _, obj in ipairs(d.all) do
        if DoesEntityExist(obj) then SetEntityNoCollisionEntity(entity, obj, true) end
    end
end

function K.openness(veh)
    local d = docks[veh]
    return d and d.u or 0.0
end

function K.sweep(seen)
    for veh in pairs(docks) do
        if not seen[veh] then remove(veh) end
    end
end

local function everyModel()
    local wanted = {}
    for _, style in pairs(styles) do
        for _, hash in pairs(style.models) do wanted[hash] = true end
    end
    return wanted
end

function K.clear()
    moving = false
    for veh in pairs(docks) do remove(veh) end
    for hash in pairs(everyModel()) do SetModelAsNoLongerNeeded(hash) end
end

function K.devHold(open, ms)
    local held = 0
    for _, d in pairs(docks) do
        d.hold = { open = open, till = GetGameTimer() + ms }
        held = held + 1
    end
    return held
end

function K.devState()
    local out = {}
    for veh, d in pairs(docks) do
        out[#out + 1] = { veh = veh, u = d.u, target = d.target, parts = #d.all, pad = d.style.padTop(d.u) }
    end
    return out
end

function K.devCensus()
    local tracked = {}
    for _, d in pairs(docks) do
        for _, obj in ipairs(d.all) do tracked[obj] = true end
    end
    local wanted = everyModel()
    local total, orphans = 0, 0
    for _, obj in ipairs(GetGamePool('CObject')) do
        if wanted[GetEntityModel(obj)] then
            total = total + 1
            if not tracked[obj] then orphans = orphans + 1 end
        end
    end
    return { total = total, orphans = orphans }
end

local function purgeStrays()
    local wanted = everyModel()
    for _, obj in ipairs(GetGamePool('CObject')) do
        if wanted[GetEntityModel(obj)] then
            SetEntityAsMissionEntity(obj, true, true)
            DetachEntity(obj, false, false)
            DeleteEntity(obj)
        end
    end
end

purgeStrays()

AddEventHandler('onResourceStop', function(name)
    if name == GetCurrentResourceName() then K.clear() end
end)
