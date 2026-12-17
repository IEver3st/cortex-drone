Pilot = {}
local P = Pilot
local C, D, U, H = Config, DroneDomain, DroneUtil, DroneHud
local DC = DroneClient
local PF = DroneProfile
local CI = Cinematic
local RESOURCE = GetCurrentResourceName()

local MODES = { normal = 'sport', sport = 'cine', cine = 'normal' }
local SPEED_MODES = { cine = true, normal = true, sport = true }
local LAST_MODE = 'cxdrone:lastMode'
local STUNGUN = joaat('WEAPON_STUNGUN')
local UNARMED = joaat('WEAPON_UNARMED')
local FUZZ = 'CAMERA_secuirity_FUZZ'
local SEE = 1 | 2 | 4 | 8 | 16
local BODIES = 2 | 4 | 8
local GROUND = 1 | 16
local SOLID = 1 | 2 | 16
local CLEAR = 0.15
local CAMERA = 1 | 2 | 4 | 16
local LEASH = math.max(0.3, C.signal.fadeStart + (1.0 - C.signal.fadeStart) * (0.85 - C.signal.obstructionPenalty))
local IDLE = { x = 0.0, y = 0.0, z = 0.0, yaw = 0.0, tilt = 0.0, lx = 0.0, ly = 0.0, any = false }
local DETACH = { leave = true, pilot = true, pilot_hit = true }
local GRAVITY = 9.81
local UP = vector3(0.0, 0.0, 1.0)
local IDENTITY = vector4(0.0, 0.0, 0.0, 1.0)
local LOOK_EASE = 10.0
local LENS_SPRING, TRICK_SPRING = 11.0, 9.0
local GRIP_FADE, FLARE_EASE, LEAN_SPRING, ROLL_SPRING, CRUISE_LEAN = 30.0, 0.8, 22.0, 15.0, 22.0
local AIR_LINEAR, AIR_SQUARE = 0.03, 0.002
local AIM_LIMIT, NOSE_SPRING, NOSE_SPEED = 90.0, 8.0, 0.4
local STILL = vector3(0.0, 0.0, 0.0)
P.glideModel = (function()
    local A = C.acro
    return {
        cruiseAir = (A.authority * GRAVITY * math.tan(math.rad(math.min(CRUISE_LEAN, A.tilt * 0.6))) / A.cruise - AIR_LINEAR) / A.cruise,
        pullOut = math.min(A.pullOut, 0.85 * (A.thrust - 1.0) * GRAVITY),
        riseMax = (A.thrust - 1.0) * GRAVITY,
        thrustMax = A.thrust * GRAVITY,
        full = math.cos(math.rad(math.min(A.tilt + 5.0, 75.0))),
        rollLimit = A.tilt + 10.0,
        guardEvery = 3,
    }
end)()
local f = {}

local function reset()
    local kb = IsUsingKeyboard(2)
    f = {
        cam = nil, view = 'gimbal', heading = 0.0, body = 0.0, gimbal = -10.0, zoom = 1.0, fov = C.camera.fov,
        vision = 'normal', light = false, mode = 'normal', boost = false, vel = vector3(0.0, 0.0, 0.0), vx = 0.0, vy = 0.0, vz = 0.0, velDirty = false,
        pitch = 0.0, roll = 0.0, lock = nil, armed = false, armHeld = 0.0, fired = -100000,
        rth = nil, landing = false, motors = false, takeoff = nil, landTimer = 0.0,
        agl = 0.0, groundProbe = {}, losProbe = {}, rangeProbe = {}, aheadProbe = {}, aboveProbe = {}, clearProbe = {},
        range = nil, rangePoint = nil, acquiring = nil, braking = false, lightPitch = C.spotlight.traverse.max, chase = 1.0, tucked = false,
        quality = 1.0, bars = 5, obstructed = false, lostSince = nil,
        health = 0.0, pedHealth = 0, zone = nil, distance = 0.0,
        nextSlow = 0, slowPhase = 0, nextHud = 0, nextPlace = 0, nextPresent = 0, sentTilt = nil, sentLight = nil,
        warned = {}, fuzz = 0.0, status = 'flying', statusUntil = 0, ending = nil,
        spin = 0.0, nextAnim = 0, legendUntil = 0, legendSig = nil, legendKey = nil, lowReturned = false, kb = kb, ids = kb and C.controls.keyboard or C.controls.pad,
        detached = nil, acro = nil, glide = nil, lens = nil, recover = nil, hardCam = false, input = {}, cine = nil, pendingLeave = false,
        pendingAcro = false, boostLatch = false, dockOffer = nil, dockHold = nil, dockArmed = nil, collision = nil,
    }
end
reset()

local function kind() return DC.session and DC.session.conf end

local function downed(ped) return IsEntityDead(ped) or GetEntityHealth(ped) <= 101 end

function P.inCarrier(ped)
    if not IsPedInAnyVehicle(ped, false) then return false end
    if not DroneCarrier then return false end
    local veh = GetVehiclePedIsIn(ped, false)
    local cfg = DroneCarrier.configFor(veh)
    if not cfg or not cfg.pilotInside then return false end
    if GetPedInVehicleSeat(veh, -1) == ped and GetEntitySpeed(veh) > 1.5 then return false end
    return true
end

local function filming() return f.cine ~= nil and f.cine.self end

local function speeds()
    local conf = kind()
    local mode = (f.boost or f.glide) and 'sport' or f.mode
    return conf.speeds[mode]
end

local function acroRate() return DC.prefs.acroRates / 100.0 end
local function acroTilt() return DC.prefs.acroTilt end

local function remember(mode)
    SetResourceKvp(LAST_MODE, mode)
end

local function keyboard() return f.kb end
local function controls() return f.kb and C.controls.keyboard or C.controls.pad end
local function pressed(name) return IsDisabledControlJustPressed(0, (f.ids or controls())[name]) end
local function held(name) return IsDisabledControlPressed(0, (f.ids or controls())[name]) end
local function released(name) return IsDisabledControlJustReleased(0, (f.ids or controls())[name]) end
local function axis(name) return GetDisabledControlNormal(0, (f.ids or controls())[name]) end

local function forward(heading)
    local h = math.rad(heading)
    return vector3(-math.sin(h), math.cos(h), 0.0), vector3(math.cos(h), math.sin(h), 0.0)
end

local function flat(v) return vector3(v.x, v.y, 0.0) end

local function approach(current, target, step)
    local delta = target - current
    local length = #delta
    if length <= step or length == 0.0 then return target end
    return current + delta * (step / length)
end

local function lerp(a, b, t) return a + (b - a) * math.min(1.0, t) end

local function present(now, force)
    if now < f.nextPresent then
        if force then f.sentLight = nil end
        return
    end
    local tilt = math.floor(f.lightPitch + 0.5)
    if not force and f.sentLight == f.light and f.sentTilt and math.abs(f.sentTilt - tilt) < 1 then return end
    f.nextPresent = now + 250
    f.sentLight, f.sentTilt = f.light, tilt
    TriggerServerEvent(RESOURCE .. ':presentation', { light = f.light, tilt = tilt })
end

local function legendRows()
    local conf = kind()
    local pad = not keyboard()
    local key = pad and {
        move = 'LS', look = 'RS', climb = 'RT LT', mode = 'R3', zoom = 'D-PAD', vision = 'RB', light = 'D-PAD',
        lock = 'X', payload = 'Y', view = 'BACK', home = 'D-PAD', leave = 'B', boost = 'A', acro = 'LB', throttle = 'RT LT', cinematic = 'L3',
    } or {
        move = 'W A S D', look = L('key.mouse'), climb = 'SPACE CTRL', mode = 'C', zoom = L('key.wheel'), vision = 'Q', light = 'F',
        lock = 'LMB', payload = 'RMB', view = 'V', home = 'Z', leave = 'BACKSPACE', boost = 'SHIFT', acro = 'X', throttle = 'SPACE CTRL', cinematic = 'H',
    }
    local c = f.cine
    if c and c.self then
        return { { label = L('legend.filmStop'), value = key.acro }, { label = L('legend.leave'), value = key.leave } }
    end
    if c then
        local shot = f.lock and c.shot and c.shot.name
        local rows = {}
        if shot == 'follow' then
            rows[1] = { label = L('legend.distanceSwing'), value = key.move }
            rows[2] = { label = L('legend.height'), value = key.climb }
        elseif shot == 'orbit' then
            rows[1] = { label = L('legend.radiusSpeed'), value = key.move }
            rows[2] = { label = L('legend.height'), value = key.climb }
        elseif shot and CI.auto[shot] then
            rows[1] = { label = L('legend.stopShot'), value = key.move }
        else
            rows[1] = { label = L('legend.move'), value = key.move }
            rows[2] = { label = L('legend.climb'), value = key.climb }
        end
        rows[#rows + 1] = { label = L(f.lock and 'legend.frame' or 'legend.pan'), value = key.look }
        rows[#rows + 1] = { label = L('legend.zoom'), value = key.zoom }
        rows[#rows + 1] = { label = L('legend.mode'), value = key.mode }
        if conf.features.track then
            rows[#rows + 1] = { label = L(f.lock and 'legend.release' or 'legend.subject'), value = key.lock }
            rows[#rows + 1] = { label = L('legend.shot'), value = key.payload }
            if C.cinematic.filmMe then rows[#rows + 1] = { label = L('legend.filmMe'), value = key.acro } end
        end
        if f.dockOffer then rows[#rows + 1] = { label = L('legend.dock'), value = f.dockOffer.key } end
        rows[#rows + 1] = { label = L('legend.cinematicOff'), value = key.cinematic }
        rows[#rows + 1] = { label = L('legend.leave'), value = key.leave }
        return rows
    end
    local racing = DC.session and DC.session.race
    if f.acro or f.glide then
        local rows = f.glide and {
            { label = L('legend.move'), value = key.move },
            { label = L('legend.climb'), value = key.climb },
        } or {
            { label = L('legend.pitchRoll'), value = key.move },
            { label = L(f.view == 'chase' and 'legend.yaw' or 'legend.pitchYaw'), value = key.look },
            { label = L('legend.throttle'), value = key.throttle },
        }
        if f.glide and f.view ~= 'chase' then
            rows[#rows + 1] = { label = L('legend.flip'), value = key.boost .. ' + ' .. key.move }
            rows[#rows + 1] = { label = L('legend.loop'), value = key.look .. ' + ' .. (pad and 'LS' or 'W') }
        end
        if racing then
            rows[#rows + 1] = { label = L('legend.view'), value = key.view }
            rows[#rows + 1] = { label = L('legend.respawn'), value = key.home }
            rows[#rows + 1] = { label = L('legend.leave'), value = key.leave }
            return rows
        end
        rows[#rows + 1] = { label = L(f.glide and 'legend.normal' or 'legend.stabilise'), value = key.acro }
        if conf.payload then
            local label = conf.payload.kind == 'taser' and 'legend.taser' or (f.armed and 'legend.detonate' or 'legend.arm')
            rows[#rows + 1] = { label = L(label), value = key.payload }
        end
        rows[#rows + 1] = { label = L('legend.view'), value = key.view }
        if f.dockOffer then rows[#rows + 1] = { label = L('legend.dock'), value = f.dockOffer.key } end
        rows[#rows + 1] = { label = L('legend.home'), value = key.home }
        rows[#rows + 1] = { label = L('legend.leave'), value = key.leave }
        return rows
    end
    local rows = {
        { label = L('legend.move'), value = key.move },
        { label = L('legend.climb'), value = key.climb },
        { label = L('legend.mode'), value = key.mode },
        { label = L('legend.boost'), value = key.boost },
        { label = L('legend.zoom'), value = key.zoom },
    }
    if conf.acro then rows[#rows + 1] = { label = L(f.pendingAcro and 'legend.normal' or 'legend.acro'), value = key.acro } end
    if conf.features.cinematic then rows[#rows + 1] = { label = L('legend.cinematic'), value = key.cinematic } end
    if conf.features.night or conf.features.thermal then rows[#rows + 1] = { label = L('legend.vision'), value = key.vision } end
    if conf.features.spotlight then rows[#rows + 1] = { label = L('legend.light'), value = key.light } end
    if conf.features.track then
        local label = 'legend.lock'
        if f.lock then label = (f.lock.point or f.lock.follow or f.lock.hiddenSince or not conf.features.follow) and 'legend.release' or 'legend.follow' end
        rows[#rows + 1] = { label = L(label), value = key.lock }
        if f.lock and f.lock.point then rows[#rows + 1] = { label = L('legend.orbit'), value = pad and 'LS' or 'A D' } end
    end
    if conf.payload and not racing then
        local label = conf.payload.kind == 'taser' and 'legend.taser' or (f.armed and 'legend.detonate' or 'legend.arm')
        rows[#rows + 1] = { label = L(label), value = key.payload }
    end
    rows[#rows + 1] = { label = L('legend.view'), value = key.view }
    if f.dockOffer then rows[#rows + 1] = { label = L('legend.dock'), value = f.dockOffer.key } end
    rows[#rows + 1] = { label = L(f.rth and 'legend.cancel' or 'legend.home'), value = key.home }
    rows[#rows + 1] = { label = L('legend.leave'), value = key.leave }
    return rows
end

local function updateLegend(now)
    local policy = DC.prefs.legend
    if policy == 'off' or ((policy ~= 'always' or f.cine) and now >= f.legendUntil) or not (lib and lib.showHelp) then
        if f.legendSig and lib and lib.hideHelp then pcall(lib.hideHelp) end
        f.legendSig, f.legendKey = nil, nil
        return
    end
    local c = f.cine
    local lk = f.lock
    local key = (f.kb and 1 or 0)
        + (f.view == 'chase' and 2 or 0)
        + (f.acro and 4 or 0)
        + (f.glide and 8 or 0)
        + (f.pendingAcro and 16 or 0)
        + (f.rth and 32 or 0)
        + (f.armed and 64 or 0)
        + ((DC.session and DC.session.race) and 128 or 0)
        + (f.dockOffer and 256 or 0)
        + (c and 512 or 0)
        + ((c and c.self) and 1024 or 0)
        + (lk and 2048 or 0)
        + ((lk and lk.follow) and 4096 or 0)
        + ((lk and lk.point) and 8192 or 0)
        + ((lk and lk.hiddenSince) and 16384 or 0)
    local shotName = c and lk and c.shot and c.shot.name or ''
    local dockKey = f.dockOffer and f.dockOffer.key or ''
    if f.legendSig and f.legendKey == key and f.legendShot == shotName and f.legendDock == dockKey and f.legendMode == f.mode then return end
    local rows = legendRows()
    local parts = {}
    for i, row in ipairs(rows) do parts[i] = row.label .. ':' .. row.value end
    local sig = table.concat(parts, '|')
    if sig == f.legendSig then
        f.legendKey, f.legendShot, f.legendDock, f.legendMode = key, shotName, dockKey, f.mode
        return
    end
    local called, accepted = pcall(lib.showHelp, rows, { compact = true })
    if called and accepted ~= false then
        f.legendSig = sig
        f.legendKey, f.legendShot, f.legendDock, f.legendMode = key, shotName, dockKey, f.mode
    end
end

local legendPx = tonumber(LocalPlayer.state.cortexHelpLegend) or 0

AddStateBagChangeHandler('cortexHelpLegend', nil, function(bagName, _, value)
    local serverId = GetPlayerServerId(PlayerId())
    if serverId <= 0 or bagName ~= ('player:%d'):format(serverId) then return end
    legendPx = tonumber(value) or 0
end)

local function hideLegend()
    if f.legendSig and lib and lib.hideHelp then pcall(lib.hideHelp) end
    f.legendSig = nil
end

local tablets = {}
local tabletWatch = false

local function deleteTablet(object)
    tablets[object] = nil
    if DoesEntityExist(object) then
        DetachEntity(object, false, true)
        SetEntityAsMissionEntity(object, true, true)
        DeleteEntity(object)
    end
end

local function removeTablet()
    for object in pairs(tablets) do deleteTablet(object) end
end

local function watchTablets()
    if tabletWatch then return end
    tabletWatch = true
    CreateThread(function()
        while next(tablets) and not DC.stopped do
            Wait(DC.piloting and 3000 or 1000)
            local ped, now = PlayerPedId(), GetGameTimer()
            for object, attachedAt in pairs(tablets) do
                local stray = not DoesEntityExist(object) or not IsEntityAttachedToEntity(object, ped)
                    or IsEntityDead(ped) or (not DC.piloting and now - attachedAt > 1000)
                if stray then deleteTablet(object) end
            end
        end
        tabletWatch = false
        if DC.stopped then removeTablet() end
    end)
end

local function attachTablet(ped)
    local prop = C.pilot.prop
    if not prop then return end
    removeTablet()
    local hash = U.loadModel(prop.model, 2000)
    if not hash then return end
    local at = GetEntityCoords(ped)
    local object = CreateObject(hash, at.x, at.y, at.z + 0.2, false, false, false)
    SetModelAsNoLongerNeeded(hash)
    SetEntityCollision(object, false, false)
    AttachEntityToEntity(object, ped, GetPedBoneIndex(ped, prop.bone), U.F(prop.offset.x), U.F(prop.offset.y), U.F(prop.offset.z),
        U.F(prop.rotation.x), U.F(prop.rotation.y), U.F(prop.rotation.z), true, true, false, false, 2, true)
    tablets[object] = U.now()
    watchTablets()
end

local function playPilotAnim(ped)
    local anim = C.pilot.anim
    if IsEntityPlayingAnim(ped, anim.dict, anim.name, 3) then return end
    if not HasAnimDictLoaded(anim.dict) and not U.loadAnim(anim.dict, 1000) then return end
    TaskPlayAnim(ped, anim.dict, anim.name, 4.0, -4.0, -1, anim.flag or 49, 0.0, false, false, false)
end

local function applyVision()
    SetNightvision(f.vision == 'night')
    SetSeethrough(f.vision == 'thermal')
end

local function applyView(drone)
    if f.cam then DetachCam(f.cam) end
    f.camAt, f.camAtX, f.camPitch, f.lastChaseHdg, f.camLastQ, f.camRel, f.chasePitch = nil, nil, nil, nil, nil, nil, nil
end

local function glideQuat(g)
    if not g.q then g.q = vector4(g.qx, g.qy, g.qz, g.qw) end
    return g.q
end

local function gimbalOffset()
    local o = C.camera.offset
    if f.glide then return U.qrot(glideQuat(f.glide), vector3(o.x, o.y, o.z)) end
    local fwd, right = forward(f.body)
    return right * o.x + fwd * o.y + vector3(0.0, 0.0, o.z)
end

local function lensPosition(drone)
    return GetEntityCoords(drone) + gimbalOffset()
end

local function lightDirection()
    return U.rotationToDirection(f.lightPitch, f.body)
end

local function aimLight(dt)
    local traverse = C.spotlight.traverse
    local want = f.gimbal
    if want < traverse.min then want = traverse.min elseif want > traverse.max then want = traverse.max end
    local lp = f.lightPitch
    if lp == want then return end
    local reach = C.spotlight.slew * dt
    local diff = want - lp
    if diff > reach then diff = reach elseif diff < -reach then diff = -reach end
    f.lightPitch = lp + diff
end

local function lit() return f.light and f.motors end

local attachCam, aimCam = (function()
    local abs = math.abs
    local attachEntity, setRot = AttachCamToEntity, SetCamRot
    local function attach(drone, offset)
        local ox, oy, oz = offset.x, offset.y, offset.z
        if f.camAtX and abs(f.camAtX - ox) < 0.0005 and abs(f.camAtY - oy) < 0.0005 and abs(f.camAtZ - oz) < 0.0005 then return end
        f.camAtX, f.camAtY, f.camAtZ = ox, oy, oz
        attachEntity(f.cam, drone, ox + 0.0, oy + 0.0, oz + 0.0, false)
    end
    local function aim(pitch, heading)
        if f.camPitch and abs(f.camPitch - pitch) < 0.001 and abs(f.camHeading - heading) < 0.001 then return end
        f.camPitch, f.camHeading = pitch, heading
        setRot(f.cam, pitch + 0.0, 0.0, heading + 0.0, 2)
    end
    return attach, aim
end)()

local function setFuzz(amount)
    amount = D.clamp(amount, 0.0, 1.0)
    if math.abs(amount - f.fuzz) < 0.02 and not (amount == 0.0 and f.fuzz > 0.0) then return end
    if amount <= 0.0 then
        ClearTimecycleModifier()
    else
        if f.fuzz <= 0.0 then SetTimecycleModifier(FUZZ) end
        SetTimecycleModifierStrength(U.F(amount))
    end
    f.fuzz = amount
end

P.col = {}

function P.col.set(drone, on)
    if f.collision == on or not drone or not DoesEntityExist(drone) then return end
    f.collision = on
    SetEntityCollision(drone, on, true)
end

function P.col.sync(drone)
    local landing = f.landing or (f.rth and (f.rth.veh or f.rth.descending))
    P.col.set(drone, not (f.takeoff or landing))
end

local function park(drone)
    Autopilot.settle(drone)
end

local function motorsOn(drone, on)
    if on then FreezeEntityPosition(drone, false) end
    f.motors = on
    f.spin = on and C.rotors.idle or 0.0
    SetVehicleKeepEngineOnWhenAbandoned(drone, on)
    SetVehicleEngineOn(drone, on, true, true)
    f.bladesSent = f.spin
    SetHeliBladesSpeed(drone, U.F(f.spin))
    SetVehicleGravity(drone, not on)
end

local function spinRotors(now, drone)
    if not f.motors then return end
    local frame = f.frame or 0
    if f.rotAt and (frame % 4) ~= 0 then return end
    local dt = f.rotAt and ((now - f.rotAt) * 0.001) or 0.016
    if dt < 0.001 then dt = 0.001 elseif dt > 0.2 then dt = 0.2 end
    f.rotAt = now
    local r = C.rotors
    local target = r.idle
    local a = f.acro or f.glide
    if a then
        local load = a.thrust / GRAVITY
        if load <= 1.0 then
            target = r.idle + (r.hover - r.idle) * load
        else
            target = r.hover + (r.full - r.hover) * D.clamp((load - 1.0) / math.max(C.acro.thrust - 1.0, 0.01), 0.0, 1.0)
        end
    else
        local tk = f.takeoff
        if not (tk and now - tk.at < 1000) then
            local sp = speeds()
            local vx, vy, vz
            if f.velDirty then
                vx, vy, vz = f.vx, f.vy, f.vz
            else
                local v = f.vel
                vx, vy, vz = v.x, v.y, v.z
            end
            local hs = math.sqrt(vx * vx + vy * vy)
            local load = hs / math.max(sp.horizontal, 0.1) + math.max(vz, 0.0) / math.max(sp.vertical, 0.1)
            target = r.hover + (r.full - r.hover) * D.clamp(load, 0.0, 1.0)
        end
    end
    if f.takeoff and now < f.takeoff.at then target = 0.0 end
    local nextSpin = f.spin + (target - f.spin) * math.min(1.0, dt * 3.0)
    if math.abs(target - nextSpin) < 1e-4 then nextSpin = target end
    f.spin = nextSpin
    local sent = f.bladesSent
    if sent and math.abs(sent - nextSpin) < 0.005 and frame < (f.bladesDue or 0) then return end
    f.bladesSent, f.bladesDue = nextSpin, frame + 90
    SetHeliBladesSpeed(drone, nextSpin + 0.0)
end

local function land(drone)
    if f.acro or f.recover or f.glide then SetEntityAngularVelocity(drone, 0.0, 0.0, 0.0) end
    f.acro, f.recover, f.glide = nil, nil, nil
    f.pitch, f.roll = 0.0, 0.0
    motorsOn(drone, false)
    DC.session.state = 'landed'
    park(drone)
    f.vel, f.vx, f.vy, f.vz, f.velDirty = vector3(0.0, 0.0, 0.0), 0.0, 0.0, 0.0, false
    f.rth, f.landing, f.takeoff, f.landTimer = nil, false, nil, 0.0
    f.collision = nil
    f.status = 'landed'
end
P.land = land

local function cineToast(kind)
    if f.cine then f.cine.toast, f.cine.toastUntil = kind, U.now() + 2500 end
end

local function syncLook()
    if f.cine then f.cine.yaw, f.cine.tilt = f.heading, f.gimbal end
end

local function vitals(ped)
    return GetEntityHealth(ped) + GetPedArmour(ped)
end

local function pilotStance(ped)
    SetCurrentPedWeapon(ped, UNARMED, true)
    SetPedCanSwitchWeapon(ped, false)
    playPilotAnim(ped)
    attachTablet(ped)
    f.pedHealth = vitals(ped)
    f.nextAnim = U.now() + 600
    TriggerServerEvent(RESOURCE .. ':pilot', { on = true, flying = f.motors })
end

local function stopSelf()
    local c = f.cine
    if not c or not c.self then return end
    c.self = false
    if f.lock and f.lock.self then f.lock = nil end
    c.shot = nil
    syncLook()
    f.legendSig = nil
    f.legendUntil = math.max(f.legendUntil, U.now() + 8000)
    cineToast('off')
    local ped = PlayerPedId()
    if IsPedInAnyVehicle(ped, true) or IsPedSwimming(ped) or downed(ped) then
        f.pendingLeave = true
        return
    end
    pilotStance(ped)
end

local function releaseLock()
    local own = f.lock and f.lock.self
    f.lock = nil
    f.legendSig = nil
    if f.cine then
        f.cine.shot = nil
        syncLook()
        if own then stopSelf() end
    end
end

local function cameraDirection()
    if f.acro then return f.acro.look end
    local g = f.glide
    if g and g.cam then return U.qrot(g.cam, vector3(0.0, 1.0, 0.0)) end
    if f.lens and f.lens.cam then return U.qrot(f.lens.cam, vector3(0.0, 1.0, 0.0)) end
    return U.rotationToDirection(f.gimbal, f.heading)
end

local function related(target, entity)
    if not entity or entity == 0 then return false end
    if entity == target then return true end
    local targetType, entityType = GetEntityType(target), GetEntityType(entity)
    if targetType == 1 and entityType == 2 then return GetVehiclePedIsIn(target, false) == entity end
    if targetType == 2 and entityType == 1 then return GetVehiclePedIsIn(entity, false) == target end
    if targetType == 1 and entityType == 1 then
        local vehicle = GetVehiclePedIsIn(target, false)
        return vehicle ~= 0 and vehicle == GetVehiclePedIsIn(entity, false)
    end
    return false
end

local function sighted(target, from, point, result)
    if not result.hit then return true end
    return related(target, result.entity) or #(result.coords - from) >= #(point - from) - 0.1
end

local function aimPoint(entity)
    local at = GetEntityCoords(entity)
    if GetEntityType(entity) == 1 then at = at + vector3(0.0, 0.0, 0.3) end
    return at
end

local function lookup(lock)
    local conf = kind()
    if not conf.features.lookup or not NetworkGetEntityIsNetworked(lock.entity) then return end
    local netId = NetworkGetNetworkIdFromEntity(lock.entity)
    CreateThread(function()
        local result = U.call('lookup', { netId = netId })
        if f.lock ~= lock or not result or not result.ok or type(result.data) ~= 'table' then return end
        lock.info = result.data
    end)
end

local function lockOn(entity, now)
    local low, high = GetModelDimensions(GetEntityModel(entity))
    local lock = { entity = entity, follow = false, since = now, info = nil, see = { {}, {} }, clear = { true, true }, hiddenSince = nil,
        low = low, high = high, top = high.z * 0.8, colour = { U.accent() } }
    lock.seen, lock.seenVel, lock.seenAt = aimPoint(entity), GetEntityVelocity(entity), now
    f.lock = lock
    f.rth = f.rth and f.rth.forced and f.rth or nil
    lookup(lock)
    f.legendSig = nil
    if f.cine then
        f.cine.shot, f.cine.fx, f.cine.fy = { name = 'track' }, 0.0, 0.0
        cineToast('shot')
    end
    U.sound('toggle')
end

local function lockPoint(point, drone, now)
    local orbit = flat(GetEntityCoords(drone) - point)
    f.lock = { point = point, follow = false, since = now, hiddenSince = nil, radius = #orbit,
        low = vector3(-0.6, -0.6, 0.0), high = vector3(0.6, 0.6, 0.5), colour = { U.accent() } }
    f.rth = f.rth and f.rth.forced and f.rth or nil
    f.legendSig = nil
    if f.cine then
        f.cine.shot, f.cine.fx, f.cine.fy = { name = 'track' }, 0.0, 0.0
        cineToast('shot')
    end
    U.sound('toggle')
end

local function aimGround(job)
    job.stage, job.probe, job.radius, job.from, job.to = 'ground', {}, nil, job.aimFrom, job.aimTo
end

local function stepAcquire(now, drone)
    local job = f.acquiring
    if not job then return end
    if now - job.started > 1000 then f.acquiring = nil; U.sound('toggle'); return end
    local flags = job.stage == 'pick' and BODIES or (job.stage == 'ground' and GROUND or SEE)
    local result = Autopilot.probe(job.probe, now, 0, job.from, job.to, flags, drone, job.radius)
    if not result then return end
    if job.stage == 'pick' then
        local entity = result.hit and result.entity or 0
        local entityType = entity ~= 0 and GetEntityType(entity) or 0
        if (entityType ~= 1 and entityType ~= 2) or entity == PlayerPedId() or entity == drone then aimGround(job); return end
        local from = GetEntityCoords(drone)
        job.stage, job.entity, job.probe, job.radius = 'confirm', entity, {}, nil
        job.from, job.to = from, aimPoint(entity)
        return
    end
    if job.stage == 'confirm' then
        if DoesEntityExist(job.entity) and sighted(job.entity, job.from, job.to, result) then
            f.acquiring = nil
            lockOn(job.entity, now)
        else
            aimGround(job)
        end
        return
    end
    f.acquiring = nil
    if result.hit then lockPoint(result.coords, drone, now) else U.sound('toggle') end
end

local function pressLock(drone)
    local conf = kind()
    if not conf.features.track or f.acquiring then return end
    if not f.lock then
        local from = lensPosition(drone)
        local to = from + cameraDirection() * conf.range
        local aimTo = from + cameraDirection() * (conf.range * 0.95)
        f.acquiring = { stage = 'pick', started = U.now(), probe = {}, from = from, to = to, aimFrom = from, aimTo = aimTo, radius = 0.6 }
        return
    elseif not f.cine and not f.lock.point and not f.lock.follow and conf.features.follow and not f.lock.hiddenSince then
        f.lock.follow = true
        f.lock.offset = GetEntityCoords(drone) - GetEntityCoords(f.lock.entity)
    else
        releaseLock()
        cineToast('shot')
    end
    f.legendSig = nil
    U.sound('toggle')
end

local function hideGrace() return f.cine and C.cinematic.hideGrace or C.track.hideGrace end

local function setSubject(lock, entity)
    if lock.entity == entity then return end
    local low, high = GetModelDimensions(GetEntityModel(entity))
    lock.entity, lock.low, lock.high, lock.top = entity, low, high, high.z * 0.8
    lock.see, lock.clear = { {}, {} }, { true, true }
end

local function ownSubject(ped)
    local vehicle = GetVehiclePedIsIn(ped, false)
    return vehicle ~= 0 and vehicle or ped
end

local function stepLock(now, drone, conf)
    local lock = f.lock
    if not lock then return end
    if lock.self then setSubject(lock, ownSubject(PlayerPedId())) end
    local origin = GetEntityCoords(drone)
    if lock.point then
        if #(lock.point - origin) > conf.range then
            releaseLock()
            U.notify('notify.lockLost', 'info')
        end
        return
    end
    local entity = lock.entity
    if not DoesEntityExist(entity) or #(GetEntityCoords(entity) - origin) > conf.range then
        releaseLock()
        U.notify('notify.lockLost', 'info')
        return
    end
    local centre = GetEntityCoords(entity)
    local top = GetOffsetFromEntityInWorldCoords(entity, 0.0, 0.0, lock.top)
    for i, point in ipairs({ centre, top }) do
        local result = Autopilot.probe(lock.see[i], now, 150, origin, point, SEE, drone)
        if result then lock.clear[i] = sighted(entity, origin, point, result) end
    end
    if lock.clear[1] or lock.clear[2] then
        lock.hiddenSince = nil
        lock.seen, lock.seenVel, lock.seenAt = aimPoint(entity), GetEntityVelocity(entity), now
        return
    end
    lock.hiddenSince = lock.hiddenSince or now
    if not lock.self and now - lock.hiddenSince > hideGrace() * 1000 then
        releaseLock()
        U.notify('notify.lockLost', 'info')
    end
end

local function lockAim(now)
    local lock = f.lock
    if lock.point then return lock.point end
    if not lock.hiddenSince then return aimPoint(lock.entity) end
    local elapsed = math.min((now - lock.seenAt) / 1000.0, hideGrace())
    return lock.seen + lock.seenVel * elapsed
end

local function startReturn(forced, reason)
    if f.rth and f.rth.forced and not forced then return end
    f.rth = { forced = forced, reason = reason }
    f.landing = false
    if f.lock and f.lock.follow then releaseLock() end
    if f.cine then
        if f.cine.self then
            releaseLock()
        elseif f.lock and f.cine.shot and f.cine.shot.name ~= 'track' then
            f.cine.shot = { name = 'track' }
            cineToast('shot')
        end
    end
    f.legendSig = nil
end
P.startReturn = startReturn

P.dock = { PROMPT = 'dock-land', TAP = 250, ARM = 3.0 }

function P.dock.hide()
    local offer = f.dockOffer
    f.dockOffer, f.dockHold = nil, nil
    if not offer then return end
    f.legendSig = nil
    if lib and lib.hideInteraction then pcall(lib.hideInteraction, P.dock.PROMPT) end
end

function P.dock.carrier(pos)
    local s = DC.session
    local range = C.flight.dockPromptRange
    if range <= 0.0 or not DroneCarrier or not s or not s.carrier or s.race then return nil end
    local veh = DroneCarrier.entityFromNet(s.carrier)
    if veh == 0 then return nil end
    local cfg = DroneCarrier.configFor(veh)
    local pad = DroneCarrier.padWorld(veh, cfg)
    if not pad then return nil end
    local gap = #(pos - pad)
    if f.dockArmed == nil then f.dockArmed = gap > P.dock.ARM end
    if not f.dockArmed then
        f.dockArmed = gap > range
        return nil
    end
    if not f.motors or f.takeoff or f.falling or f.lostSince or f.landing or f.rth or filming() or s.battery <= 0.0 then return nil end
    if gap > range + (f.dockOffer and 2.0 or 0.0) then return nil end
    return veh, cfg
end

function P.dock.update(pos)
    local veh, cfg = P.dock.carrier(pos)
    if not veh then P.dock.hide(); return end
    local key = keyboard() and 'E' or 'D-PAD'
    local offer = f.dockOffer
    if offer and offer.veh == veh and offer.key == key then return end
    P.dock.hide()
    f.dockOffer = { veh = veh, key = key }
    f.legendSig = nil
    if not (lib and lib.showInteraction) then return end
    local p = cfg.pad
    local top = DroneDock.lift(cfg, veh) + DroneDock.rise(cfg, veh)
    pcall(lib.showInteraction, {
        id = P.dock.PROMPT, label = L('prompt.land'), key = key, priority = 60,
        holdDuration = math.floor(C.flight.dockHoldSeconds * 1000.0),
        anchor = {
            type = 'entity', entity = veh, model = GetEntityModel(veh),
            offset = { x = p.x + 0.0, y = p.y + 0.0, z = p.z + top + 0.3 },
            maxDistance = 25.0, markerDistance = 0.0, alwaysPrompt = true,
        },
    })
end

function P.dock.hold(now)
    local offer = f.dockOffer
    if not offer then return nil end
    local shared = controls().dock == controls().home
    if pressed('dock') then
        f.dockHold = now
        if lib and lib.startInteractionHold then pcall(lib.startInteractionHold, P.dock.PROMPT) end
    end
    local result = shared and 'wait' or nil
    if not f.dockHold then return result end
    if not held('dock') then
        if shared and now - f.dockHold < P.dock.TAP then result = 'tap' end
        f.dockHold = nil
        if lib and lib.cancelInteractionHold then pcall(lib.cancelInteractionHold, P.dock.PROMPT) end
    elseif now - f.dockHold >= C.flight.dockHoldSeconds * 1000.0 then
        local veh = offer.veh
        P.dock.hide()
        startReturn(false, 'dock')
        if f.rth and f.rth.reason == 'dock' then
            f.rth.veh = veh
            if DroneDock and DroneCarrier then DroneDock.launch(veh, DroneCarrier.configFor(veh)) end
        end
        U.sound('toggle')
        result = 'docking'
    end
    return result
end

local function acroLook(q, tilt)
    local t = math.rad(tilt)
    return U.qrot(q, vector3(0.0, math.cos(t), math.sin(t)))
end

local function enterAcro(drone)
    if f.velDirty then f.vel = vector3(f.vx, f.vy, f.vz); f.velDirty = false end
    local q = U.quaternion(drone)
    f.acro = { q = q, thrust = GRAVITY, sx = 0.0, sy = 0.0, kick = vector3(0.0, 0.0, 0.0), chase = f.heading, look = acroLook(q, acroTilt()), gimbal = f.gimbal }
    f.recover, f.boost, f.landing, f.rth, f.braking, f.acquiring = nil, false, false, nil, false, nil
    f.range, f.rangePoint = nil, nil
    if f.lock then releaseLock() end
    f.legendSig = nil
    f.legendUntil = math.max(f.legendUntil, U.now() + 10000)
end

local function exitAcro(drone)
    if not f.acro then return end
    local a = f.acro
    f.recover = { q = a.q, tilt = acroTilt(), ends = U.now() + 1500 }
    f.acro = nil
    if f.view == 'chase' then f.heading = a.chase % 360.0 end
    f.pitch, f.roll, f.body, f.gimbal = 0.0, 0.0, f.heading, a.gimbal
    SetEntityAngularVelocity(drone, 0.0, 0.0, 0.0)
    f.legendSig = nil
    f.legendUntil = math.max(f.legendUntil, U.now() + 10000)
end

local spring = (function()
    local abs, exp = math.abs, math.exp
    return function(x, rate, goal, dt, w)
        local gap = x - goal
        if abs(gap) < 1e-5 and abs(rate) < 1e-4 then return goal, 0.0 end
        local c = rate + w * gap
        local e = exp(-w * dt)
        local nx, nr = goal + (gap + c * dt) * e, (rate - w * c * dt) * e
        if abs(nx - goal) < 1e-5 and abs(nr) < 1e-4 then return goal, 0.0 end
        return nx, nr
    end
end)()

local function lookPitch(g)
    local excess = g.view - D.clamp(g.view, -AIM_LIMIT, AIM_LIMIT)
    local past, gain = math.abs(excess), C.acro.lookFlip - 1.0
    local pitch = past + gain * (past < LOOK_EASE and past * past / (2.0 * LOOK_EASE) or past - LOOK_EASE * 0.5)
    return excess < 0.0 and -pitch or pitch
end

local function setLookPitch(g, pitch)
    if pitch == 0.0 then
        g.view = D.clamp(g.view, -AIM_LIMIT, AIM_LIMIT)
        return
    end
    local p, flip = math.abs(pitch), C.acro.lookFlip
    local bend = (flip - 1.0) / (2.0 * LOOK_EASE)
    local past
    if p >= LOOK_EASE * (1.0 + flip) * 0.5 then
        past = (p + (flip - 1.0) * LOOK_EASE * 0.5) / flip
    elseif math.abs(bend) < 1e-6 then
        past = p
    else
        past = (math.sqrt(math.max(0.0, 1.0 + 4.0 * bend * p)) - 1.0) / (2.0 * bend)
    end
    g.view = pitch > 0.0 and AIM_LIMIT + past or -AIM_LIMIT - past
end

local function glideAim(g)
    return D.clamp(g.view, -AIM_LIMIT, AIM_LIMIT)
end

local function glideLook(g, tilt, now)
    local cam = C.camera
    if f.view == 'chase' then
        if tilt == 0.0 then return end
        if lookPitch(g) == 0.0 then g.view = D.clamp(g.view + tilt, cam.gimbalMin, cam.gimbalMax) end
        return
    end
    if tilt == 0.0 and not C.debug and not g.unwind and g.view >= -AIM_LIMIT and g.view <= AIM_LIMIT and (not f.agl or f.agl >= 1.0) then
        return
    end
    local probe = nil
    if C.debug then
        probe = f.lookProbe
        if not probe then
            probe = { since = now, frames = 0, zero = 0, up = 0.0, down = 0.0, settle = 0, breaks = 0, folds = 0, peak = 0.0 }
            f.lookProbe = probe
        end
        probe.frames = probe.frames + 1
        if tilt == 0.0 then probe.zero = probe.zero + 1 elseif tilt > 0.0 then probe.up = probe.up + tilt else probe.down = probe.down - tilt end
    end
    if tilt ~= 0.0 and math.abs(tilt) > 6.0 * GetFrameTime() then g.looked, g.lookRate, g.unwind, g.level = now, 0.0, false, nil end
    local level = lookPitch(g) == 0.0
    local view = g.view + tilt
    local edge = D.clamp(view, -AIM_LIMIT, AIM_LIMIT)
    if level and view ~= edge then
        local detent = C.acro.loopDetent
        g.press = (g.press or 0.0) + (view - edge)
        if math.abs(g.press) < detent then
            view = edge
        else
            view = edge + g.press - (g.press > 0.0 and detent or -detent)
            g.press = 0.0
            if probe then probe.breaks = probe.breaks + 1 end
        end
        if probe then probe.peak = math.max(probe.peak, math.abs(g.press)) end
    elseif level and (g.press or 0.0) * tilt < 0.0 then
        local left = math.abs(g.press) - math.abs(tilt)
        g.press = left > 0.0 and (g.press > 0.0 and left or -left) or 0.0
    end
    g.view = view
    if f.agl < 1.0 and level then g.view = glideAim(g) end
    local pitch = lookPitch(g)
    if math.abs(pitch) >= 360.0 then
        setLookPitch(g, pitch > 0.0 and pitch - 360.0 or pitch + 360.0)
        pitch = lookPitch(g)
    end
    local total = glideAim(g) + pitch
    if pitch ~= 0.0 and math.abs(total) >= 360.0 - C.acro.levelBand then
        local goal = total > 0.0 and 360.0 or -360.0
        g.nose, g.view, g.press = g.nose + pitch - goal, total - goal, 0.0
        g.lookRate, g.unwind, g.level = 0.0, false, nil
        if probe then probe.folds = probe.folds + 1 end
    end
    if probe and now - probe.since >= 100 then
        local aim, look = glideAim(g), lookPitch(g)
        if math.abs(aim) >= 80.0 or look ~= 0.0 or probe.breaks > 0 or probe.folds > 0 then
            print(('[cortex-drone] lookprobe t=%d f=%d zero=%d up=%.1f down=%.1f peak=%.1f press=%.1f aim=%.1f look=%.1f settle=%d unwind=%s breaks=%d folds=%d heading=%.0f'):format(
                now, probe.frames, probe.zero, probe.up, probe.down, probe.peak, g.press or 0.0, aim, look, probe.settle, tostring(g.unwind), probe.breaks, probe.folds, f.heading))
        end
        f.lookProbe = nil
    end
end

local function settleLook(g, dt)
    if f.lookProbe then f.lookProbe.settle = f.lookProbe.settle + 1 end
    g.press = 0.0
    local pitch = lookPitch(g)
    if not g.unwind then
        if pitch == 0.0 then
            g.lookRate = 0.0
            return
        end
        g.unwind, g.level = true, math.abs(pitch) >= 20.0
    end
    local total = g.level and glideAim(g) + pitch or pitch
    local goal = math.abs(total) > 180.0 and (total > 0.0 and 360.0 or -360.0) or 0.0
    local nextTotal, rate = spring(total, g.lookRate, goal, dt, TRICK_SPRING)
    if math.abs(goal - nextTotal) < 0.05 or (nextTotal - goal) * (total - goal) < 0.0 then
        if g.level then g.nose, g.view = g.nose + pitch - goal, 0.0 else setLookPitch(g, 0.0) end
        g.lookRate, g.unwind, g.level = 0.0, false, nil
        return
    end
    g.lookRate = rate
    if not g.level then
        setLookPitch(g, nextTotal)
    elseif nextTotal > AIM_LIMIT then
        setLookPitch(g, nextTotal - AIM_LIMIT)
    elseif nextTotal < -AIM_LIMIT then
        setLookPitch(g, nextTotal + AIM_LIMIT)
    else
        g.view = nextTotal
    end
end

local function settleTurn(q, spin, dt)
    if q.w == 1.0 and q.x == 0.0 and q.y == 0.0 and q.z == 0.0 and spin.x == 0.0 and spin.y == 0.0 and spin.z == 0.0 then return IDENTITY, STILL end
    if q.w < 0.0 then q = vector4(-q.x, -q.y, -q.z, -q.w) end
    local s = math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z)
    local scale = s > 1e-9 and math.deg(2.0 * math.atan(s, q.w)) / s or 0.0
    if s * scale < 0.05 and #spin < 1.0 then return IDENTITY, STILL end
    local x, vx = spring(q.x * scale, spin.x, 0.0, dt, TRICK_SPRING)
    local y, vy = spring(q.y * scale, spin.y, 0.0, dt, TRICK_SPRING)
    local z, vz = spring(q.z * scale, spin.z, 0.0, dt, TRICK_SPRING)
    return U.qturn(vector3(math.rad(x), math.rad(y), math.rad(z))), vector3(vx, vy, vz)
end

local function enterGlide(drone)
    local lens = f.lens or { pitch = 0.0, pitchRate = 0.0, roll = 0.0, rollRate = 0.0 }
    f.lens = nil
    if not f.velDirty then f.vx, f.vy, f.vz = f.vel.x, f.vel.y, f.vel.z end
    local q = U.quaternion(drone)
    f.glide = { q = q, qx = q.x, qy = q.y, qz = q.z, qw = q.w, turnIdle = true, pitch = f.pitch, roll = f.roll, pitchRate = 0.0, rollRate = 0.0, bank = 0.0, rate = 0.0, ease = 0.0, turn = IDENTITY, spin = STILL, lookRate = 0.0, unwind = false,
        nose = 0.0, noseRate = 0.0, view = f.gimbal, looked = 0, heading = f.heading, thrust = GRAVITY, cam = nil, dev = nil,
        lensPitch = lens.pitch, lensPitchRate = lens.pitchRate, lensRoll = lens.roll, lensRollRate = lens.rollRate }
    f.recover, f.boost, f.landing, f.rth, f.braking, f.acquiring = nil, false, false, nil, false, nil
    if f.lock then releaseLock() end
    f.legendSig = nil
    f.legendUntil = math.max(f.legendUntil, U.now() + 10000)
end

local function exitGlide(drone)
    local g = f.glide
    if not g then return end
    if f.velDirty then
        f.vel = vector3(f.vx, f.vy, f.vz)
        f.velDirty = false
    end
    f.glide = nil
    SetEntityAngularVelocity(drone, 0.0, 0.0, 0.0)
    f.body = f.heading
    local mount = f.gimbal
    f.gimbal = D.clamp(glideAim(g), C.camera.gimbalMin, C.camera.gimbalMax)
    if math.abs(lookPitch(g)) > 2.0 or U.qangle(g.turn, IDENTITY) > 2.0 or math.abs(g.nose) > 2.0 then
        f.recover = { q = glideQuat(g), tilt = mount, ends = U.now() + 1500 }
        f.pitch, f.roll = 0.0, 0.0
    else
        f.lens = { pitch = g.lensPitch, pitchRate = g.lensPitchRate, roll = g.lensRoll, rollRate = g.lensRollRate }
    end
    f.legendSig = nil
    f.legendUntil = math.max(f.legendUntil, U.now() + 10000)
end

local function startAcro(drone, conf)
    if not conf.acro or not f.motors or f.takeoff or f.lostSince or (f.rth and f.rth.forced) or DC.session.battery <= 0.0 then return false end
    if DC.prefs.acroControls == 'manual' then enterAcro(drone) else enterGlide(drone) end
    return true
end

local function grounded()
    return not f.motors or f.takeoff ~= nil
end

local function toggleAcro(drone, conf)
    if f.acro or f.glide or f.pendingAcro then
        if f.acro then exitAcro(drone) elseif f.glide then exitGlide(drone) end
        f.pendingAcro = false
        remember(f.mode)
    elseif conf.acro and grounded() and DC.session.state ~= 'crashed' and DC.session.battery > 0.0 then
        f.pendingAcro = true
        remember('acro')
    elseif startAcro(drone, conf) then
        remember('acro')
    else
        return
    end
    f.legendSig = nil
    U.sound('toggle')
end

local function settlePendingAcro(drone, conf)
    if not f.pendingAcro or grounded() then return end
    f.pendingAcro = false
    f.legendSig = nil
    if f.rth or f.landing then return end
    startAcro(drone, conf)
end

local function applyStartMode(conf)
    local want = DC.prefs.startMode
    if want == 'last' then want = GetResourceKvpString(LAST_MODE) end
    if want == 'acro' then
        f.mode, f.pendingAcro = 'normal', conf.acro == true
    else
        f.mode = SPEED_MODES[want] and want or 'normal'
    end
end

local function holdRaceAcro(drone)
    if f.acro or f.glide then return end
    if DC.prefs.acroControls == 'manual' then enterAcro(drone) else enterGlide(drone) end
end

local function subjectVel(dt)
    local c, lock = f.cine, f.lock
    if lock.point then return STILL end
    local raw = lock.hiddenSince and lock.seenVel or GetEntityVelocity(lock.entity)
    if c.velOf ~= lock then
        c.velOf, c.vel = lock, raw
    else
        c.vel = c.vel + (raw - c.vel) * (1.0 - math.exp(-dt / 0.25))
    end
    return c.vel
end

local function cineSubject(now)
    local c, lock, subject = f.cine, f.lock, f.cine.subject
    if lock.point then
        subject.at, subject.vel, subject.heading, subject.vehicle = lock.point, STILL, f.heading, false
    else
        local entity = lock.entity
        subject.at = lockAim(now)
        subject.vel = c.velOf == lock and c.vel or (lock.hiddenSince and lock.seenVel or GetEntityVelocity(entity))
        subject.heading = GetEntityHeading(entity)
        subject.vehicle = GetEntityType(entity) == 2
    end
    return subject
end

local function shoot(name, drone, now)
    local c = f.cine
    c.shot = CI.begin(name, cineSubject(now), GetEntityCoords(drone), c.shot)
    f.legendSig = nil
    cineToast('shot')
end

local function nextShot(drone, now)
    local c = f.cine
    if not f.lock or not c.shot then cineToast('need'); U.sound('toggle'); return end
    shoot(CI.next(c.shot.name), drone, now)
    U.sound('toggle')
end

local function startSelf(drone, now)
    local c = f.cine
    local conf = kind()
    if not C.cinematic.filmMe or not conf.features.track or not f.motors or f.takeoff or f.lostSince or f.rth or f.landing or f.agl < 0.4 then
        U.sound('toggle')
        return
    end
    local ped = PlayerPedId()
    local lock = { self = true, follow = false, since = now, hiddenSince = nil, colour = { U.accent() } }
    setSubject(lock, ownSubject(ped))
    lock.seen, lock.seenVel, lock.seenAt = aimPoint(lock.entity), GetEntityVelocity(lock.entity), now
    f.acquiring = nil
    f.lock = lock
    c.self, c.fx, c.fy = true, 0.0, 0.0
    local keep = c.shot and c.shot.name ~= 'track' and c.shot.name or 'follow'
    c.shot = nil
    shoot(keep, drone, now)
    f.boost = false
    StopAnimTask(ped, C.pilot.anim.dict, C.pilot.anim.name, 2.0)
    removeTablet()
    SetPedCanSwitchWeapon(ped, true)
    TriggerServerEvent(RESOURCE .. ':pilot', { on = false, flying = true })
    f.legendUntil = now + 8000
    U.sound('toggle')
end

local function keepFollow(c, drone)
    local lock = f.lock
    if not lock or not lock.entity or lock.self or not (c.shot and c.shot.name == 'follow') or not kind().features.follow
        or not DoesEntityExist(lock.entity) then return end
    lock.follow = true
    lock.offset = GetEntityCoords(drone) - GetEntityCoords(lock.entity)
end

local function endCinematic(drone)
    local c = f.cine
    if not c then return end
    if c.self then releaseLock() end
    keepFollow(c, drone)
    f.cine = nil
    if c.speed and f.mode == c.speed then f.mode = c.mode end
    f.legendSig = nil
end

local function toggleCinematic(drone, conf, now)
    if f.cine then
        endCinematic(drone)
        f.legendUntil = math.max(f.legendUntil, now + 10000)
        U.sound('toggle')
        return
    end
    if not conf.features.cinematic or f.falling or f.ending then return end
    if f.acro then exitAcro(drone) elseif f.glide then exitGlide(drone) end
    f.pendingAcro = false
    local speed = C.cinematic.speedMode or nil
    if f.velDirty then f.vel = vector3(f.vx, f.vy, f.vz); f.velDirty = false end
    f.cine = { mode = f.mode, speed = speed, shot = nil, self = false, fx = 0.0, fy = 0.0, yaw = f.heading, tilt = f.gimbal,
        tv = f.vel, subject = {}, toast = nil, toastUntil = 0 }
    if speed then f.mode = speed end
    f.boost = false
    if f.lock then
        local follow = f.lock.follow
        f.lock.follow = false
        if follow then shoot('follow', drone, now) else f.cine.shot = { name = 'track' } end
    end
    cineToast('on')
    f.legendSig = nil
    f.legendUntil = now + 8000
    U.sound('toggle')
end

local function fireTaser(drone)
    local conf = kind()
    local payload = conf.payload
    if U.now() - f.fired < payload.cooldown * 1000 or DC.session.payload <= 0 then U.sound('toggle'); return end
    local origin = GetOffsetFromEntityInWorldCoords(drone, 0.0, 0.2, -0.15)
    local target
    if f.lock and f.lock.entity and DoesEntityExist(f.lock.entity) then
        if f.lock.hiddenSince then U.sound('toggle'); return end
        target = aimPoint(f.lock.entity)
    else
        local from = lensPosition(drone)
        local to = from + cameraDirection() * (payload.range + 10.0)
        local _, hit, coords = GetShapeTestResult(StartExpensiveSynchronousShapeTestLosProbe(from.x, from.y, from.z, to.x, to.y, to.z, SEE, drone, 7))
        target = (hit == 1 or hit == true) and coords or to
    end
    if #(target - origin) > payload.range then U.notify('notify.taserRange', 'info'); return end
    f.fired = U.now()
    CreateThread(function()
        local result = U.call('payload', {})
        if not result or not result.ok then f.fired = -100000; return end
        if DC.session then
            DC.session.payload = result.data and result.data.left or math.max(0, DC.session.payload - 1)
            local level = result.data and result.data.battery
            DC.session.battery = math.max(0.0, D.finite(level) and math.min(level, DC.session.battery) or DC.session.battery - C.battery.taserShot)
        end
        RequestWeaponAsset(STUNGUN, 31, 0)
        local deadline = U.now() + 1000
        while not HasWeaponAssetLoaded(STUNGUN) and U.now() < deadline do Wait(0) end
        if not DoesEntityExist(drone) then return end
        local from = GetOffsetFromEntityInWorldCoords(drone, 0.0, 0.2, -0.15)
        ShootSingleBulletBetweenCoordsIgnoreEntity(from.x, from.y, from.z, target.x, target.y, target.z, 1, true, STUNGUN,
            PlayerPedId(), true, false, -1.0, drone, false)
    end)
end

local function detonate(drone)
    if f.ending then return end
    f.ending = 'detonating'
    local conf = kind()
    local at = GetEntityCoords(drone)
    CreateThread(function()
        local result = U.call('payload', {})
        if not result or not result.ok or not (result.data and result.data.detonate) then
            f.ending = nil
            f.armed = false
            U.notify('notify.payloadFailed')
            return
        end
        local payload = conf.payload
        if DoesEntityExist(drone) then at = GetEntityCoords(drone) end
        AddOwnedExplosion(PlayerPedId(), at.x, at.y, at.z, payload.explosion, U.F(payload.scale), true, false, 1.0)
        U.deleteEntity(drone)
        P.stop('detonated')
        DC.session = nil
    end)
end

local function crash(drone, reason)
    if f.ending then return end
    if DC.session and DC.session.race then
        f.ending = 'crashed'
        f.acro, f.glide, f.recover, f.lock, f.rth = nil, nil, nil, nil, nil
        SetEntityAngularVelocity(drone, 0.0, 0.0, 0.0)
        motorsOn(drone, false)
        FreezeEntityPosition(drone, true)
        f.status = 'crashed'
        present(U.now(), true)
        U.sound('lost')
        TriggerEvent('cortex-drone:raceCrashed', reason)
        return
    end
    local conf = kind()
    if conf.payload and conf.payload.kind == 'explosive' and f.armed then detonate(drone); return end
    f.ending = 'crashed'
    if f.velDirty then f.vel = vector3(f.vx, f.vy, f.vz); f.velDirty = false end
    DC.session.state = 'crashed'
    if f.acro then f.acro.thrust = 0.0 end
    if f.glide then SetEntityAngularVelocity(drone, 0.0, 0.0, 0.0) end
    f.glide = nil
    motorsOn(drone, false)
    f.light, f.lock, f.rth = false, nil, nil
    f.status = 'crashed'
    present(U.now(), true)
    U.sound('lost')
    local session = DC.session
    local shown = U.now() + 1600
    CreateThread(function()
        Wait(1600)
        if DC.session and DC.session ~= session then return end
        P.stop('crashed')
    end)
    CreateThread(function()
        local result = U.call('crash', { reason = reason })
        local left = shown - U.now()
        if left > 0 then Wait(left) end
        if DC.session ~= session or (result and result.ok and result.data and result.data.destroyed) then return end
        U.notify('notify.crashed', 'info')
    end)
end

local function warningFor(now, conf, cine)
    local s = DC.session
    if f.status == 'crashed' then return 'crashed', 'critical' end
    if f.lostSince then return 'signal_lost', 'critical' end
    if s.battery <= 0.0 then return 'battery_empty', 'critical' end
    if s.battery < 12.0 then return 'battery_critical', 'critical' end
    if f.zone then return 'no_fly', 'caution' end
    if not cine then
        if f.lock and f.lock.hiddenSince then return 'target_hidden', 'caution' end
        if f.braking then return 'obstacle', 'caution' end
        if f.agl >= conf.maxAltitude - 0.5 then return 'altitude_limit', 'caution' end
        if not s.race then
            if f.bars <= 2 and f.quality > 0.0 then return 'signal_weak', 'caution' end
            if f.obstructed then return 'link_obstructed', 'caution' end
            if s.battery <= C.battery.returnAt + 10.0 then return 'battery_low', 'caution' end
            if f.distance > conf.range * 0.9 then return 'range_limit', 'caution' end
        end
    end
    if f.rth then return f.rth.veh and 'landing' or 'returning', 'caution' end
    if f.landing then return 'landing', 'caution' end
end

local function warn(code, now)
    if not code then return end
    local seen = f.warned[code]
    f.warned[code] = now
    if type(seen) == 'number' and now - seen < 5000 then return end
    if code == 'signal_lost' or code == 'crashed' then U.sound('lost')
    elseif code ~= 'returning' and code ~= 'landing' then U.sound('warning') end
end

local function targetInfo(lock, origin)
    if lock.point then return { kind = 'object', title = L('lock.point'), hidden = false, range = #(lock.point - origin) } end
    local entity = lock.entity
    if lock.hiddenSince and lock.card then
        local card = {}
        for key, value in pairs(lock.card) do card[key] = value end
        card.hidden, card.range = true, #(lock.seen - origin)
        return card
    end
    local info = lock.info or {}
    local range = #(GetEntityCoords(entity) - origin)
    if GetEntityType(entity) == 2 then
        if not lock.label then
            local name = GetDisplayNameFromVehicleModel(GetEntityModel(entity))
            local label = GetLabelText(name)
            lock.label = label == 'NULL' and name or label
            lock.plate = (GetVehicleNumberPlateText(entity) or ''):gsub('^%s+', ''):gsub('%s+$', '')
        end
        lock.card = { kind = 'vehicle', title = lock.label, plate = lock.plate, owner = info.owner, speed = GetEntitySpeed(entity) }
    elseif GetEntityType(entity) == 1 then
        lock.card = { kind = 'person', title = info.name or L('ui.person'), detail = info.job, speed = GetEntitySpeed(entity) }
    else
        lock.card = { kind = 'object', title = L('ui.object') }
    end
    local card = {}
    for key, value in pairs(lock.card) do card[key] = value end
    card.hidden, card.range = false, range
    return card
end

local power = { usage = {}, cruise = {} }

function power.accessories(flags)
    flags.spotlight, flags.thermal, flags.night, flags.track = lit(), f.vision == 'thermal', f.vision == 'night', f.lock ~= nil
    return flags
end

local function drainFlags()
    local usage = power.usage
    local a = f.acro or f.glide
    if a then
        usage.mode, usage.load, usage.hover, usage.boost = 'acro', a.thrust / GRAVITY, nil, nil
    else
        local vx, vy, vz
        if f.velDirty then
            vx, vy, vz = f.vx, f.vy, f.vz
        else
            local v = f.vel
            vx, vy, vz = v.x, v.y, v.z
        end
        usage.mode, usage.load = f.mode, nil
        usage.hover, usage.boost = (vx * vx + vy * vy) < 0.25 and math.abs(vz) < 0.3, f.boost
    end
    usage.motors = f.motors
    return power.accessories(usage)
end

function power.cruiseFlags()
    power.cruise.mode = f.mode
    return power.accessories(power.cruise)
end

local function placeAt(pos)
    local street = GetStreetNameAtCoord(pos.x, pos.y, pos.z)
    local road = street ~= 0 and GetStreetNameFromHashKey(street) or ''
    local area = GetLabelText(GetNameOfZone(pos.x, pos.y, pos.z))
    if area == 'NULL' then area = '' end
    if road == '' and area == '' then return nil end
    return { street = road, area = area }
end

local function homeTrip(pos, home)
    local dx, dy = home.x - pos.x, home.y - pos.y
    local dist = math.sqrt(dx * dx + dy * dy)
    local cruise = dist > 20.0 and math.max(pos.z, home.z - 1.0 + C.flight.returnAltitude) or pos.z
    local drop = math.max(0.0, cruise - home.z + 1.0)
    local final = math.min(drop, 4.0)
    local travel = dist > 2.5 and dist / C.flight.returnSpeed + 1.5 or 0.0
    return (cruise - pos.z) / 5.0 + travel + (drop - final) / 3.0 + final / C.flight.landingSpeed
end

local hudState = (function()
    local sqrt, floor, max = math.sqrt, math.floor, math.max
    local hudBuf = {}
    local warnBuf = {}
    local normalDrainFlags = { mode = 'normal' }
    return function(now, conf, drone, pos)
        local s = DC.session
        local vx, vy, vz
        if f.velDirty then
            vx, vy, vz = f.vx, f.vy, f.vz
        else
            local v = f.vel
            vx, vy, vz = v.x, v.y, v.z
        end
        local fwdSpeed = sqrt(vx * vx + vy * vy)
        local draw = f.drainRate or D.drainPerSecond(conf, drainFlags(), s.capacity)
        local home = f.home
        if not home then
            home = Autopilot.home()
            f.home = home
        end
        local dx, dy = home.x - pos.x, home.y - pos.y
        local distHomeSq = dx * dx + dy * dy
        if now >= f.nextPlace then
            f.nextPlace = now + 2000
            local px, py = f.placeX, f.placeY
            if not px or (pos.x - px) * (pos.x - px) + (pos.y - py) * (pos.y - py) > 225.0 then
                f.placeX, f.placeY = pos.x, pos.y
                f.place = placeAt(pos)
            end
        end
        local trip = f.motors and distHomeSq > 6.25 and homeTrip(pos, home) or nil
        local status = f.status
        if f.status ~= 'crashed' and f.status ~= 'starting' and f.status ~= 'landed' then
            if f.lostSince then status = 'lost'
            elseif f.rth then status = (f.rth.descending or f.rth.veh) and 'landing' or 'returning'
            elseif f.landing then status = 'landing'
            elseif f.lock then status = f.lock.follow and 'following' or 'tracking'
            else status = 'flying' end
        end
        local payload
        if conf.payload and not s.race then
            local ready = conf.payload.kind == 'explosive' or (now - f.fired >= conf.payload.cooldown * 1000 and s.payload > 0)
            payload = { kind = conf.payload.kind, count = s.payload, ready = ready, armed = f.armed }
        end
        local c = f.cine
        local code, severity = warningFor(now, conf, c ~= nil)
        warn(code, now)
        local target = f.lock and (f.lock.point or DoesEntityExist(f.lock.entity)) and targetInfo(f.lock, pos) or nil
        local cine = c and {
            shot = f.lock and c.shot and c.shot.name or 'free', self = c.self, frame = DC.prefs.cineFrame,
            toast = now < c.toastUntil and c.toast or nil,
        } or nil
        local h = hudBuf
        h.mode = (f.acro or f.glide or f.pendingAcro) and 'acro' or f.mode
        h.boost = f.boost
        h.status = status
        h.battery = s.battery
        h.throttle = f.acro and floor(f.acro.thrust / (C.acro.thrust * GRAVITY) * 100.0 + 0.5) or nil
        h.remaining = f.motors and s.battery / max(draw, 0.0001) or s.battery / D.drainPerSecond(conf, normalDrainFlags, s.capacity)
        h.signal = f.bars
        h.heading = U.compass(f.heading)
        h.home = distHomeSq > 9.0 and U.compass(U.heading(dx, dy)) or nil
        h.altitude = f.agl
        h.distance = f.distance
        h.hspeed = fwdSpeed
        h.vspeed = vz
        h.gimbal = f.glide and D.clamp(glideAim(f.glide), C.camera.gimbalMin, C.camera.gimbalMax) or f.gimbal
        h.zoom = f.zoom
        h.vision = f.vision
        h.view = f.view
        h.light = f.light
        h.lightPitch = f.lightPitch
        h.range = (not f.lock and f.view == 'gimbal') and f.range or nil
        h.trip = trip
        if trip then
            local cLit, cVis, cLock, cCap = lit(), f.vision, f.lock ~= nil, s.capacity
            if f.cDrainMode ~= f.mode or f.cDrainLit ~= cLit or f.cDrainVis ~= cVis or f.cDrainLock ~= cLock or f.cDrainCap ~= cCap then
                f.cDrainMode, f.cDrainLit, f.cDrainVis, f.cDrainLock, f.cDrainCap = f.mode, cLit, cVis, cLock, cCap
                f.cDrain = D.drainPerSecond(conf, power.cruiseFlags(), cCap)
            end
            h.reserve = s.battery - trip * f.cDrain
        else
            h.reserve = nil
        end
        h.ahead = f.clearance
        h.place = f.place
        h.lock = f.lock and (f.lock.follow and 'following' or 'tracking') or nil
        h.target = target
        h.payload = payload
        if code then
            warnBuf.code, warnBuf.severity = code, severity
            h.warning = warnBuf
        else
            h.warning = nil
        end
        h.cine = cine
        return h
    end
end)()

local function drawBracket(lock)
    local entity, low, high = lock.entity, lock.low, lock.high
    local minX, minY, maxX, maxY = 2.0, 2.0, -1.0, -1.0
    local seen = false
    for i = 0, 7 do
        local x = (i & 1) == 0 and low.x or high.x
        local y = (i & 2) == 0 and low.y or high.y
        local z = (i & 4) == 0 and low.z or high.z
        local world = lock.point and (lock.point + vector3(x, y, z)) or GetOffsetFromEntityInWorldCoords(entity, x, y, z)
        local onScreen, sx, sy = GetScreenCoordFromWorldCoord(world.x, world.y, world.z)
        if onScreen then
            seen = true
            minX, minY = math.min(minX, sx), math.min(minY, sy)
            maxX, maxY = math.max(maxX, sx), math.max(maxY, sy)
        end
    end
    if not seen then return end
    local w, h = GetActiveScreenResolution()
    local u = 1.0 / 1080.0
    local ty, tx = 3.0 * u, 3.0 * u * (h / w)
    local pad = 8.0 * u
    minX, maxX = minX - pad * (h / w), maxX + pad * (h / w)
    minY, maxY = minY - pad, maxY + pad
    local lx = math.min((maxX - minX) * 0.3, 28.0 * u * (h / w))
    local ly = math.min((maxY - minY) * 0.3, 28.0 * u)
    local r, g, b = U.I(lock.colour[1]), U.I(lock.colour[2]), U.I(lock.colour[3])
    for _, corner in ipairs({ { minX, minY, 1, 1 }, { maxX, minY, -1, 1 }, { minX, maxY, 1, -1 }, { maxX, maxY, -1, -1 } }) do
        local cx, cy, sx, sy = corner[1], corner[2], corner[3], corner[4]
        DrawRect(U.F(cx + sx * lx * 0.5), U.F(cy), U.F(lx), U.F(ty), r, g, b, 235)
        DrawRect(U.F(cx), U.F(cy + sy * ly * 0.5), U.F(tx), U.F(ly), r, g, b, 235)
    end
end

local function drawSpotlight(drone)
    local s = C.spotlight
    local from = U.lampPosition(drone)
    local dir = lightDirection()
    DrawSpotLightWithShadow(from.x, from.y, from.z, dir.x, dir.y, dir.z, U.I(s.colour[1]), U.I(s.colour[2]), U.I(s.colour[3]),
        U.F(s.distance), U.F(s.brightness), U.F(s.hardness), U.F(s.radius), U.F(s.falloff), 7)
    if f.vision ~= 'thermal' then DroneVolume.draw(drone, from, dir) end
end

local IO = (function()
    local ctrlNorm = GetDisabledControlNormal
    local ctrlPressed = IsDisabledControlPressed
    local ctrlJust = IsDisabledControlJustPressed
    local sqrt, abs = math.sqrt, math.abs
    local cUp, cDown, cBoost, cMode, cAcro, cCine, cVis, cSpot, cView, cHome, cLock, cPay, cZIn, cZOut = 22, 36, 21, 26, 73, 74, 44, 23, 0, 20, 24, 25, 172, 173
    local hasCine, hasVis, hasSpot, hasTrack, hasAcro, hasPay, zMaxCache = false, false, false, false, false, false, 1.0

    local function syncInputs(ids, conf)
        if ids then
            cUp, cDown, cBoost, cMode, cAcro = ids.up, ids.down, ids.boost, ids.mode, ids.acro
            cCine, cVis, cSpot, cView, cHome = ids.cinematic, ids.vision, ids.spotlight, ids.view, ids.home
            cLock, cPay, cZIn, cZOut = ids.lock, ids.payload, ids.zoomIn, ids.zoomOut
        end
        if conf then
            local ft = conf.features
            hasCine = ft.cinematic == true
            hasVis = ft.night == true or ft.thermal == true
            hasSpot = ft.spotlight == true
            hasTrack = ft.track == true
            hasAcro = conf.acro == true
            hasPay = conf.payload ~= false and conf.payload ~= nil
            zMaxCache = conf.zoomMax or 1.0
        end
    end

    local function readInput(now, dt)
        local kb = f.kb
        local x = ctrlNorm(0, 30)
        local y = -ctrlNorm(0, 31)
        local stick = P.devStick
        if stick and now < stick.till then x, y = stick.x, stick.y end
        local z
        if kb then
            z = (ctrlPressed(0, cUp) and 1.0 or 0.0) - (ctrlPressed(0, cDown) and 1.0 or 0.0)
        else
            z = ctrlNorm(0, cUp) - ctrlNorm(0, cDown)
        end
        local lx, ly = ctrlNorm(0, 1), ctrlNorm(0, 2)
        if lx == 0.0 and ly == 0.0 and x == 0.0 and y == 0.0 and z == 0.0 then
            return IDLE
        end
        local yaw, tilt = 0.0, 0.0
        if lx ~= 0.0 or ly ~= 0.0 then
            local fovFactor = f.fov / C.camera.fov
            if kb then
                local scale = 8.0 * (DC.prefs.sensitivity / 100.0) * fovFactor
                yaw = -lx * scale
                tilt = -ly * scale
            else
                if lx ~= 0.0 then yaw = -lx * speeds().yaw * dt * fovFactor end
                if ly ~= 0.0 then tilt = -ly * 70.0 * dt * fovFactor end
            end
            if DC.prefs.invert then tilt = -tilt end
        end
        local magSq = x * x + y * y
        if magSq > 1.0 then
            local inv = 1.0 / sqrt(magSq)
            x, y = x * inv, y * inv
        end
        local input = f.input
        input.x, input.y, input.z, input.yaw, input.tilt, input.lx, input.ly = x, y, z, yaw, tilt, lx, ly
        input.any = magSq > 0.0225 or abs(z) > 0.15
        return input
    end

    local function handleButtons(now, dt, drone, conf)
        local s = DC.session
        local racing = s and s.race
        local c = f.cine
        if c and c.self then
            if ctrlJust(0, cAcro) then releaseLock(); U.sound('toggle'); f.nextHud = 0 end
            return
        end
        if racing then
            if ctrlJust(0, cHome) then crash(drone, 'reset'); return end
        else
            if hasCine and ctrlJust(0, cCine) then toggleCinematic(drone, conf, now); f.nextHud = 0 end
            if ctrlJust(0, cMode) then
                if f.acro then exitAcro(drone) elseif f.glide then exitGlide(drone) elseif not f.pendingAcro then f.mode = MODES[f.mode] or 'normal' end
                f.pendingAcro = false
                f.legendSig = nil
                if not f.cine then remember(f.mode) end
                f.nextHud = 0
                U.sound('toggle')
            end
        end
        if c then
            if ctrlJust(0, cAcro) then startSelf(drone, now); f.nextHud = 0 end
        elseif not racing and hasAcro and ctrlJust(0, cAcro) then
            toggleAcro(drone, conf)
            f.nextHud = 0
        end
        if not (f.acro or f.glide or c) and f.mode ~= 'sport' then
            local prevBoost = f.boost
            if DC.prefs.boost == 'toggle' then
                if ctrlJust(0, cBoost) then f.boostLatch = not f.boostLatch end
                f.boost = f.boostLatch
            elseif (f.frame or 0) % 2 == 0 then
                f.boostLatch = false
                f.boost = ctrlPressed(0, cBoost)
            end
            if f.boost ~= prevBoost then f.nextHud = 0 end
        elseif f.boost or f.boostLatch then
            f.boost, f.boostLatch = false, false
            f.nextHud = 0
        end
        if hasVis and ctrlJust(0, cVis) then
            local features = conf.features
            local order = { 'normal' }
            if features.night then order[#order + 1] = 'night' end
            if features.thermal then order[#order + 1] = 'thermal' end
            local index = 1
            for i, value in ipairs(order) do if value == f.vision then index = i end end
            f.vision = order[index % #order + 1]
            applyVision()
            f.nextHud = 0
            U.sound('toggle')
        end
        if hasSpot and ctrlJust(0, cSpot) then
            f.light = not f.light
            DC.session.light = f.light
            present(now, true)
            f.nextHud = 0
            U.sound('toggle')
        end
        if ctrlJust(0, cView) then
            f.view = f.view == 'gimbal' and 'chase' or 'gimbal'
            applyView(drone)
            f.nextHud = 0
            U.sound('toggle')
        end
        if not racing and f.motors and not f.lostSince then
            local docking = f.dockOffer and P.dock.hold(now) or nil
            local home
            if docking then home = docking == 'tap' else home = ctrlJust(0, cHome) end
            if home then
                if f.rth and not f.rth.forced then f.rth = nil; f.legendSig = nil else startReturn(false, 'pilot') end
                f.nextHud = 0
                U.sound('toggle')
            end
        end
        if not racing and hasTrack and f.motors and not (f.acro or f.glide) and ctrlJust(0, cLock) then pressLock(drone); f.nextHud = 0 end
        if c then
            if ctrlJust(0, cPay) then nextShot(drone, now); f.nextHud = 0 end
        elseif hasPay and f.motors and not racing then
            if conf.payload.kind == 'taser' then
                if ctrlJust(0, cPay) then fireTaser(drone); f.nextHud = 0 end
            elseif f.armed then
                if ctrlJust(0, cPay) then detonate(drone); f.nextHud = 0 end
            else
                if ctrlPressed(0, cPay) then
                    f.armHeld = f.armHeld + dt
                    if f.armHeld >= conf.payload.armSeconds then
                        f.armed, f.armHeld, f.legendSig = true, 0.0, nil
                        f.nextHud = 0
                        U.sound('warning')
                    end
                else
                    f.armHeld = 0.0
                end
            end
        end
        if zMaxCache > 1.0 then
            local zoom = f.zoom
            local origZoom = zoom
            local canIn, canOut = zoom < zMaxCache, zoom > 1.0
            if f.kb then
                if canIn and ctrlJust(0, 241) then zoom = zoom * 1.18 end
                if canOut and ctrlJust(0, 242) then zoom = zoom / 1.18 end
            end
            if (f.frame or 0) % 2 == 0 then
                if canIn and ctrlPressed(0, cZIn) then zoom = zoom * (1.0 + 3.2 * dt) end
                if canOut and ctrlPressed(0, cZOut) then zoom = zoom / (1.0 + 3.2 * dt) end
            end
            if zoom ~= origZoom then
                if zoom < 1.0 then zoom = 1.0 elseif zoom > zMaxCache then zoom = zMaxCache end
                f.zoom = zoom
                f.nextHud = 0
            end
        end
    end

    return { read = readInput, buttons = handleButtons, sync = syncInputs }
end)()

local function flightTarget(dt, input, drone, pos, conf)
    local sp = speeds()
    local fwd, right = forward(f.heading)
    local tv = (fwd * input.y + right * input.x) * sp.horizontal + vector3(0.0, 0.0, input.z * sp.vertical)

    if f.lock and f.lock.follow and not f.lock.hiddenSince and DoesEntityExist(f.lock.entity) then
        local lock = f.lock
        lock.offset = lock.offset + (fwd * input.y + right * input.x) * sp.horizontal * dt + vector3(0.0, 0.0, input.z * sp.vertical * dt)
        local home = GetEntityCoords(PlayerPedId())
        local want = GetEntityCoords(lock.entity) + lock.offset
        local leash = want - home
        local limit = conf.range * LEASH
        local leashed = #leash > limit
        if leashed then want = home + leash * (limit / #leash) end
        local follow = (want - pos) * 1.4 + (leashed and vector3(0.0, 0.0, 0.0) or GetEntityVelocity(lock.entity))
        local cap = conf.speeds.sport.horizontal * 1.3
        if #follow > cap then follow = follow * (cap / #follow) end
        tv = follow
    end

    local c = f.cine
    local shot = c and f.lock and c.shot
    if shot and shot.name ~= 'track' then
        if CI.auto[shot.name] and input.any then
            c.shot = { name = 'track' }
            f.legendSig = nil
            cineToast('shot')
        else
            local now = U.now()
            local done
            tv, done = CI.step(shot, cineSubject(now), pos, input, dt, sp, f.lock.hiddenSince ~= nil, f.agl >= conf.maxAltitude - 1.0)
            if f.agl < 1.5 and tv.z < 0.0 then tv = vector3(tv.x, tv.y, math.max(0.0, (1.0 - f.agl) * 2.0)) end
            if done then shoot(c.self and 'follow' or 'track', drone, now) end
        end
    end

    if not c and f.lock and f.lock.point then
        local lock = f.lock
        local rel = flat(pos - lock.point)
        local r = #rel
        local out = r > 0.05 and rel / r or -forward(f.heading)
        local tangent = vector3(-out.y, out.x, 0.0)
        lock.radius = math.max(math.min(lock.radius, C.track.orbitMinRadius), lock.radius - input.y * sp.horizontal * dt)
        local orbit = math.min(sp.horizontal, math.sqrt(sp.accel * 0.8 * math.max(r, 1.0)))
        local hold = D.clamp((lock.radius - r) * 1.5, -sp.horizontal, sp.horizontal)
        local glide = tangent * (input.x * orbit) + out * hold
        if #glide > sp.horizontal then glide = glide * (sp.horizontal / #glide) end
        tv = glide + vector3(0.0, 0.0, input.z * sp.vertical)
    end

    if f.rth then
        if input.any and not f.rth.forced then
            f.rth = nil
            f.legendSig = nil
        else
            if not f.rth.veh and DC.session and DC.session.carrier and DroneCarrier then
                local veh = DroneCarrier.entityFromNet(DC.session.carrier)
                if veh ~= 0 then
                    local cfg = DroneCarrier.configFor(veh)
                    local pad = DroneCarrier.padWorld(veh, cfg)
                    if pad and #flat(pad - pos) <= 10.0 then
                        f.rth.veh = veh
                        if DroneDock then DroneDock.launch(veh, cfg) end
                    end
                end
            end
            local rv, heading, landed
            if f.rth.veh then
                SetEntityNoCollisionEntity(drone, f.rth.veh, true)
                if DroneDock then DroneDock.ghost(f.rth.veh, drone) end
                rv, heading, landed = Autopilot.dockStep(f.rth, drone, pos)
            end
            if not rv then
                f.rth.veh = nil
                rv, heading, landed = Autopilot.returnStep(f.rth, drone, pos, f.agl, dt)
            end
            if landed then land(drone); return vector3(0.0, 0.0, 0.0) end
            tv = rv
            local yawRate = f.rth.veh and 5.0 or 2.5
            if heading and not f.lock then f.heading = f.heading + U.angleDelta(f.heading, heading) * math.min(1.0, dt * yawRate) end
        end
    elseif f.landing then
        tv = vector3(tv.x * 0.3, tv.y * 0.3, Autopilot.descent(f.agl))
        if f.agl < 0.4 then land(drone); return vector3(0.0, 0.0, 0.0) end
    end

    if f.zone and not conf.ignoreNoFly then
        local out = vector3(pos.x - f.zone.x, pos.y - f.zone.y, 0.0)
        local length = #out
        if length > 0.01 then
            out = out / length
            local inward = tv.x * out.x + tv.y * out.y
            if inward < 0.0 then tv = tv - out * inward end
            tv = tv + out * 6.0
        end
    end
    if f.agl >= conf.maxAltitude and tv.z > 0.0 then tv = vector3(tv.x, tv.y, f.agl > conf.maxAltitude + 2.0 and -1.0 or 0.0) end
    return tv
end

local function brake(tv, dir, result, pos, reach, decel)
    if not result or not result.hit then return tv, false end
    local gap = (result.coords - pos).x * dir.x + (result.coords - pos).y * dir.y + (result.coords - pos).z * dir.z
    if gap <= 0.0 or gap > reach then return tv, false end
    local room = gap - C.sensing.radius - C.sensing.margin
    local allowed = room > 0.0 and math.sqrt(2.0 * decel * room) or room * 2.0
    local along = tv.x * dir.x + tv.y * dir.y + tv.z * dir.z
    if along <= allowed then return tv, false end
    return tv - dir * (along - allowed), true
end

local function sense(now, tv, drone, pos, conf)
    f.braking = false
    if not conf.sensing then return tv end
    local s = C.sensing
    local sp = speeds()
    local decel = sp.accel * 1.6
    local h = flat(tv)
    if #h < 0.05 then h = flat(f.vel) end
    local speed = #h
    if speed > 0.05 then
        local dir = h / speed
        local reach = s.margin + s.radius + speed * s.lookahead + speed * speed / (2.0 * decel)
        local result = Autopilot.probe(f.aheadProbe, now, 50, pos, pos + dir * reach, SOLID, drone, s.radius)
        if result then f.ahead = result end
        local braked
        tv, braked = brake(tv, dir, f.ahead, pos, reach, decel)
        f.braking = braked
    else
        f.ahead = nil
    end
    if tv.z > 0.3 then
        local up = vector3(0.0, 0.0, 1.0)
        local reach = s.margin + s.radius + tv.z * s.lookahead + tv.z * tv.z / (2.0 * sp.accel * 1.4)
        local result = Autopilot.probe(f.aboveProbe, now, 50, pos, pos + up * reach, SOLID, drone, s.radius)
        if result then f.above = result end
        local braked
        tv, braked = brake(tv, up, f.above, pos, reach, sp.accel * 1.4)
        f.braking = f.braking or braked
    else
        f.above = nil
    end
    return tv
end

function power.out(now)
    if f.light then
        f.light = false
        DC.session.light = false
        present(now, true)
    end
    if f.vision ~= 'normal' then
        f.vision = 'normal'
        applyVision()
    end
    if f.lock then releaseLock() end
end

local function drainBattery(now, conf)
    local s = DC.session
    if s.race then return end
    local elapsed = f.batAt and ((now - f.batAt) * 0.001) or 0.0
    f.batAt = now
    if s.battery <= 0.0 then power.out(now); return end
    f.drainAt = now + 500
    local rate = D.drainPerSecond(conf, drainFlags(), s.capacity)
    f.drainRate = rate
    if rate <= 0.0 or elapsed <= 0.0 then return end
    if elapsed > 1.0 then elapsed = 1.0 end
    s.battery = math.max(0.0, s.battery - rate * elapsed)
    if s.battery <= 0.0 then power.out(now) end
end

local function blankAdopt()
    return { hit = 0, hitGain = 0.0, engine = 0, engineGain = 0.0, rejected = 0, rejectedGain = 0.0, top = 0.0 }
end

local function tally(a, kind, gain)
    a[kind], a[kind .. 'Gain'], a.top = a[kind] + 1, a[kind .. 'Gain'] + gain, math.max(a.top, gain)
end

local function note(kind, measured)
    if f.velDirty then f.vel = vector3(f.vx, f.vy, f.vz); f.velDirty = false end
    local gain = #measured - #f.vel
    f.adopt, f.adoptTotal = f.adopt or blankAdopt(), f.adoptTotal or blankAdopt()
    tally(f.adopt, kind, gain)
    tally(f.adoptTotal, kind, gain)
end

local function collide(drone, conf)
    f.touched = HasEntityCollidedWithAnything(drone)
    if not f.touched then return 0.0, false end
    local measured = GetEntityVelocity(drone)
    if f.velDirty then f.vel = vector3(f.vx, f.vy, f.vz); f.velDirty = false end
    local impact = #(f.vel - measured)
    local threshold = (conf.payload and conf.payload.kind == 'explosive' and f.armed) and conf.payload.impactSpeed or C.flight.crashSpeed
    if impact > threshold then crash(drone, 'impact'); return 1.0, true end
    note('hit', measured)
    f.vel, f.vx, f.vy, f.vz, f.velDirty = measured, measured.x, measured.y, measured.z, false
    return impact / threshold, false
end

local function expo(value)
    local e = DC.prefs.acroExpo / 100.0
    return value * (1.0 - e) + value * value * value * e
end

local function ramp(current, want, dt)
    local time = C.acro.keyRamp
    if time <= 0.0 then return want end
    local step = dt / time
    if math.abs(want) < math.abs(current) or want * current < 0.0 then step = step * 3.0 end
    return current + D.clamp(want - current, -step, step)
end

local function nearest(current, heading)
    local flipped = (heading + 180.0) % 360.0
    return math.abs(U.angleDelta(current, heading)) <= math.abs(U.angleDelta(current, flipped)) and heading or flipped
end

local function chaseHeading(a, q)
    local right = U.qrot(q, vector3(1.0, 0.0, 0.0))
    local fwd = U.qrot(q, vector3(0.0, 1.0, 0.0))
    if fwd.x * fwd.x + fwd.y * fwd.y < 0.0025 then return a.chase end
    if right.x * fwd.y - right.y * fwd.x >= 0.0 then return U.heading(fwd.x, fwd.y) end
    return nearest(a.chase, U.heading(fwd.x, fwd.y))
end

local function contact(drone, conf)
    local hit, crashed = collide(drone, conf)
    if crashed then return hit, true end
    if hit == 0.0 and ((f.frame or 0) % 3 == 0) then
        local measured = GetEntityVelocity(drone)
        local v = f.vel
        local dx, dy, dz = measured.x - v.x, measured.y - v.y, measured.z - v.z
        if dx * dx + dy * dy + dz * dz > 2.25 then
            if measured.x * measured.x + measured.y * measured.y + measured.z * measured.z < v.x * v.x + v.y * v.y + v.z * v.z then
                note('engine', measured)
                f.vel = measured
            else
                note('rejected', measured)
            end
        end
    end
    return hit, false
end

local function bound(v, pos, conf, dt)
    if f.zone and not conf.ignoreNoFly then
        local out = vector3(pos.x - f.zone.x, pos.y - f.zone.y, 0.0)
        local length = #out
        if length > 0.01 then
            out = out / length
            local inward = v.x * out.x + v.y * out.y
            if inward < 0.0 then v = v - out * inward end
            v = v + out * (12.0 * dt)
        end
    end
    if f.agl >= conf.maxAltitude and v.z > 0.0 then v = vector3(v.x, v.y, f.agl > conf.maxAltitude + 2.0 and -1.0 or 0.0) end
    if #v > 80.0 then v = v * (80.0 / #v) end
    return v
end

local function touchdown(drone, input, v, dt, after)
    if DC.session.race then return false end
    if f.agl < 0.4 and input.z < -0.5 and #v < 1.0 then
        f.landTimer = f.landTimer + dt
        if f.landTimer > after then land(drone); return true end
    else
        f.landTimer = 0.0
    end
    return false
end

local function flyAcro(dt, drone, conf, input, pos)
    local a, A = f.acro, C.acro
    local hit, crashed = contact(drone, conf)
    if crashed then return true end
    if hit > 0.12 and A.tumble > 0.0 then
        local spin = math.rad(A.tumble)
        a.kick = a.kick + vector3(math.random() * 2.0 - 1.0, math.random() * 2.0 - 1.0, (math.random() * 2.0 - 1.0) * 0.4) * (spin * hit)
        if #a.kick > spin * 1.5 then a.kick = a.kick * (spin * 1.5 / #a.kick) end
    end

    local sx, sy = input.x, input.y
    if keyboard() then sx, sy = ramp(a.sx, input.x, dt), ramp(a.sy, input.y, dt) end
    a.sx, a.sy = sx, sy
    local look, turn, stickPitch, stickYaw = 0.0, 0.0, 0.0, 0.0
    if keyboard() then
        local scale = DC.prefs.sensitivity / 100.0 * A.mouse * 8.0 * f.fov / C.camera.fov
        look, turn = -input.ly * scale, -input.lx * scale
    else
        stickPitch, stickYaw = -input.ly, -input.lx
    end
    if DC.prefs.invert then look, stickPitch = -look, -stickPitch end
    if f.view == 'chase' then look, stickPitch = 0.0, 0.0 end
    local rate = acroRate()
    local pitchRate = expo(D.clamp(stickPitch - sy, -1.0, 1.0)) * A.pitchRate * rate
    local rollRate = expo(D.clamp(sx, -1.0, 1.0)) * A.rollRate * rate
    local yawRate = expo(D.clamp(stickYaw, -1.0, 1.0)) * A.yawRate * rate
    local turnBy = vector3(math.rad(pitchRate * dt + look), math.rad(rollRate * dt), math.rad(yawRate * dt + turn)) + a.kick * dt
    a.kick = a.kick * math.exp(-dt * 5.0)
    a.q = U.qnorm(U.qmul(a.q, U.qturn(turnBy)))
    local q = a.q

    local top = A.thrust * GRAVITY
    local z = D.clamp(input.z, -1.0, 1.0)
    local want = z >= 0.0 and GRAVITY + z * (top - GRAVITY) or GRAVITY * (1.0 + z)
    a.thrust = a.thrust + (want - a.thrust) * math.min(1.0, dt * 12.0)

    local v = f.vel
    local drag = GRAVITY * math.sqrt(A.thrust * A.thrust - 1.0) / (A.topSpeed * A.topSpeed)
    v = bound(v + (U.qrot(q, UP) * a.thrust - UP * GRAVITY - v * (#v * drag + 0.05)) * dt, pos, conf, dt)
    f.vel = v
    if touchdown(drone, input, v, dt, 0.6) then return false end

    SetEntityQuaternion(drone, U.F(q.x), U.F(q.y), U.F(q.z), U.F(q.w))
    SetEntityVelocity(drone, U.F(v.x), U.F(v.y), U.F(v.z))
    local spin = U.qrot(q, turnBy) * (1.0 / dt)
    if #spin > 25.0 then spin = spin * (25.0 / #spin) end
    SetEntityAngularVelocity(drone, U.F(spin.x), U.F(spin.y), U.F(spin.z))

    a.look = acroLook(q, acroTilt())
    if a.look.x * a.look.x + a.look.y * a.look.y > 0.0025 then f.heading = U.heading(a.look.x, a.look.y) end
    f.body = f.heading
    a.chase = a.chase + U.angleDelta(a.chase, chaseHeading(a, q)) * math.min(1.0, dt * 2.5)
    return false
end

local flyGlide = (function()
    local sin, cos, atan, acos, sqrt, exp, abs, min, max = math.sin, math.cos, math.atan, math.acos, math.sqrt, math.exp, math.abs, math.min, math.max
    local setVel, setQuat, setAngVel = SetEntityVelocity, SetEntityQuaternion, SetEntityAngularVelocity
    local hasCollided, getEntityVel = HasEntityCollidedWithAnything, GetEntityVelocity
    local ctrlPressed = IsDisabledControlPressed
    local RAD = math.pi / 180.0
    local HALF_RAD = math.pi / 360.0
    local DEG = 180.0 / math.pi

    local A = C.acro
    local GM = P.glideModel
    local A_CRUISE, A_CLIMB, A_DESCENT = A.cruise, A.climb, A.descent
    local A_TILT, A_RESPONSE, A_AUTHORITY = A.tilt, A.response, A.authority
    local A_GRIP, A_BRAKE, A_CARVE = A.grip, A.brake, A.carve
    local A_DIVE_ACCEL, A_FLOAT, A_LEVEL_BAND = A.diveAccel, A.float, A.levelBand
    local A_NOSE, A_KEY_EASE, A_CREEP = A.nose, A.keyEase, A.creep
    local A_FLOOR, A_FLIP_RATE, A_KEY_RAMP = A.floor, A.flipRate, A.keyRamp
    local A_LOOK_REST, A_VIEW_PITCH = A.lookRest * 1000.0, A.viewPitch
    local CAM_GMIN, CAM_GMAX = C.camera.gimbalMin, C.camera.gimbalMax
    local GM_CRUISE_AIR, GM_PULL_OUT = GM.cruiseAir, GM.pullOut
    local GM_RISE_MAX, GM_THRUST_MAX = GM.riseMax, GM.thrustMax
    local GM_FULL, GM_ROLL_LIMIT = GM.full, GM.rollLimit
    local MIN_ASK_SQ = (0.05 * A_CRUISE) * (0.05 * A_CRUISE)
    local FLARE_DEN = A_CRUISE * FLARE_EASE
    local NOSE_DEN = A_CRUISE * NOSE_SPEED
    local CREEP_CAP = min(A_CREEP, A_CRUISE)
    local CREEP_SPAN = max(A_CRUISE - CREEP_CAP, 0.001)
    local INV_LEVEL_BAND = 1.0 / max(A_LEVEL_BAND, 0.001)

    local function clamp(v, lo, hi)
        if v < lo then return lo end
        if v > hi then return hi end
        return v
    end

    local function fastSinCos(a)
        if a > -0.7 and a < 0.7 then
            local a2 = a * a
            return a * (1.0 - a2 * (0.16666666666666666 - a2 * 0.008333333333333333)),
                1.0 - a2 * (0.5 - a2 * 0.041666666666666664)
        end
        return sin(a), cos(a)
    end

    local function fastExpNeg(y)
        if y < 1.0 then
            return 1.0 / (1.0 + y * (1.0 + y * (0.5 + y * (0.16666666666666666 + y * 0.041666666666666664))))
        end
        return exp(-y)
    end

    local function fastAtanDeg(u)
        if u > -1.0 and u < 1.0 then
            return (u / (1.0 + 0.28 * u * u)) * DEG
        end
        return atan(u) * DEG
    end

    function P.glideModel.turnAngle(q)
        return 2.0 * acos(min(1.0, abs(q.w))) * DEG
    end

    local function composeQuat(sz, cz, sp, cp, sr, cr, g, look)
        local lx, ly, lz, lw = sp * cr, cp * sr, sp * sr, cp * cr
        local ax, ay, az, aw = cz * lx - sz * ly, cz * ly + sz * lx, cz * lz + sz * lw, cz * lw - sz * lz
        if look == 0.0 and g.turnIdle then
            return ax, ay, az, aw
        end
        local hl = look * HALF_RAD
        local sl, cl = sin(hl), cos(hl)
        if g.turnIdle then
            return aw * sl + ax * cl, ay * cl + az * sl, az * cl - ay * sl, aw * cl - ax * sl
        end
        local t = g.turn
        local bx, by, bz, bw = cl * t.x + sl * t.w, cl * t.y - sl * t.z, cl * t.z + sl * t.y, cl * t.w - sl * t.x
        return aw * bx + ax * bw + ay * bz - az * by,
            aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw,
            aw * bw - ax * bx - ay * by - az * bz
    end

    function P.glideModel.upOf(q)
        local x, y, z, w = q.x, q.y, q.z, q.w
        return vector3(2.0 * (x * z + w * y), 2.0 * (y * z - w * x), 1.0 - 2.0 * (x * x + y * y))
    end

    return function(now, dt, drone, conf, input, pos)
        local g = f.glide
        local frame = f.frame or 0
        if hasCollided(drone) then
            local _, crashed = collide(drone, conf)
            if crashed then return true end
        else
            f.touched = false
            local checkPeriod = g.hx and 12 or 6
            if frame % checkPeriod == 0 then
                local measured = getEntityVel(drone)
                local evx, evy, evz
                if f.velDirty then
                    evx, evy, evz = f.vx, f.vy, f.vz
                else
                    local v = f.vel
                    evx, evy, evz = v.x, v.y, v.z
                end
                local dx, dy, dz = measured.x - evx, measured.y - evy, measured.z - evz
                if dx * dx + dy * dy + dz * dz > 2.25 then
                    if measured.x * measured.x + measured.y * measured.y + measured.z * measured.z < evx * evx + evy * evy + evz * evz then
                        note('engine', measured)
                        f.vel, f.vx, f.vy, f.vz, f.velDirty = measured, measured.x, measured.y, measured.z, false
                    else
                        note('rejected', measured)
                    end
                end
            end
        end

        local mx, my, fx, fy = input.x, input.y, 0.0, 0.0
        local dev = g.dev
        local chase = f.view == 'chase'
        local devOn = dev and now < dev.ends
        if devOn then
            mx, my, fx, fy = dev.x, dev.y, dev.fx, dev.fy
            f.heading = (f.heading + dev.yaw * dt) % 360.0
            if dev.look ~= 0.0 then glideLook(g, dev.look * dt, now) end
        elseif not chase and ctrlPressed(0, f.ids.boost) then
            mx, my, fx, fy = 0.0, 0.0, -input.y, input.x
        end

        local vx, vy, vz
        if f.velDirty then
            vx, vy, vz = f.vx, f.vy, f.vz
        else
            local v0 = f.vel
            vx, vy, vz = v0.x, v0.y, v0.z
        end
        local iz = input.z
        local heading = f.heading
        if not devOn and not f.touched and not f.zone and mx == 0.0 and my == 0.0 and iz == 0.0
            and vx == 0.0 and vy == 0.0 and vz == 0.0 and g.turnIdle and not g.unwind
            and g.view >= -AIM_LIMIT and g.view <= AIM_LIMIT and heading == g.heading
            and g.pitch == 0.0 and g.roll == 0.0 and g.bank == 0.0 and g.rate == 0.0 and g.nose == 0.0
            and g.pitchRate == 0.0 and g.rollRate == 0.0 and g.noseRate == 0.0 and abs(g.thrust - GRAVITY) < 0.01
            and (chase or (g.lensPitch == 0.0 and g.lensRoll == 0.0 and g.lensPitchRate == 0.0 and g.lensRollRate == 0.0)) then
            g.ease = 0.0
            g.physDt = 0.0
            f.landTimer = 0.0
            local view = clamp(g.view, CAM_GMIN, CAM_GMAX)
            g.view, f.gimbal = view, view
            if g.yawOf ~= heading then
                local h = heading * HALF_RAD
                local sz, cz = sin(h), cos(h)
                g.yawOf, g.yawS, g.yawC = heading, sz, cz
                local sh, ch = 2.0 * sz * cz, cz * cz - sz * sz
                f.fwdOf, f.fwdX, f.fwdY, f.rightX, f.rightY = heading, -sh, ch, ch, sh
            elseif f.fwdOf ~= heading then
                local sz, cz = g.yawS, g.yawC
                local sh, ch = 2.0 * sz * cz, cz * cz - sz * sz
                f.fwdOf, f.fwdX, f.fwdY, f.rightX, f.rightY = heading, -sh, ch, ch, sh
            end
            local drifted = not g.hx or abs(pos.x - g.hx) > 0.025 or abs(pos.y - g.hy) > 0.025 or abs(pos.z - g.hz) > 0.025
            local due = frame >= (g.poseDue or 0)
            if drifted or due then
                g.hx, g.hy, g.hz = pos.x, pos.y, pos.z
                setVel(drone, 0.0, 0.0, 0.0)
            end
            if due or not g.px then
                g.poseDue = frame + 20
                local qz, qw = g.yawS, g.yawC
                g.px, g.py, g.pz, g.pw = 0.0, 0.0, qz, qw
                g.qx, g.qy, g.qz, g.qw = 0.0, 0.0, qz, qw
                setQuat(drone, 0.0, 0.0, qz, qw)
                g.stillSent, g.avx, g.avy, g.avz = true, 0.0, 0.0, 0.0
                setAngVel(drone, 0.0, 0.0, 0.0)
            end
            if chase then
                g.cam = nil
            elseif not g.cam or g.camHdg ~= heading or g.camGmb ~= view then
                local sz, cz = g.yawS, g.yawC
                local sg, cg = fastSinCos(view * HALF_RAD)
                g.cam = vector4(cz * sg, sz * sg, sz * cg, cz * cg)
                g.camHdg, g.camGmb = heading, view
            end
            f.pitch, f.roll, f.body = 0.0, 0.0, heading
            return false
        end
        g.hx = nil

        local pdt = (g.physDt or 0.0) + dt
        if chase and pdt < 0.022 and g.px and not f.touched and not f.zone and f.agl >= 2.0
            and g.turnIdle and not g.unwind and fx == 0.0 and fy == 0.0
            and mx == g.lastMx and my == g.lastMy and iz == g.lastIz then
            g.physDt = pdt
            f.body = heading
            return false
        end
        if pdt > 0.1 then pdt = 0.1 end
        g.physDt = 0.0
        g.lastMx, g.lastMy, g.lastIz = mx, my, iz
        dt = pdt

        if chase or (f.agl < 1.0 and g.turnIdle) or (f.agl < 1.0 and #g.spin < 1.0 and U.qangle(g.turn, IDENTITY) < 1.0) then fx, fy = 0.0, 0.0 end
        if fx ~= 0.0 or fy ~= 0.0 then
            local flipRate = A_FLIP_RATE * acroRate()
            local want = vector3(fx, fy, 0.0) * flipRate
            local gap = want - g.spin
            local step = f.kb and A_KEY_RAMP > 0.0 and flipRate / A_KEY_RAMP * dt or math.huge
            g.spin = #gap > step and g.spin + gap * (step / #gap) or want
            g.turn = U.qnorm(U.qmul(g.turn, U.qturn(g.spin * (dt * RAD))))
            g.turnIdle = false
        elseif not g.turnIdle then
            g.turn, g.spin = settleTurn(g.turn, g.spin, dt)
            local t = g.turn
            g.turnIdle = t.w == 1.0 and t.x == 0.0 and t.y == 0.0 and t.z == 0.0 and g.spin == STILL
        end
        local turned = g.turnIdle and 0.0 or GM.turnAngle(g.turn)
        local view = g.view
        local look, aim
        if not g.unwind and view >= -AIM_LIMIT and view <= AIM_LIMIT then
            look, aim = 0.0, view
            if chase then
                if view < CAM_GMIN then view = CAM_GMIN elseif view > CAM_GMAX then view = CAM_GMAX end
                g.view, aim = view, view
            end
        else
            if now - g.looked > A_LOOK_REST then settleLook(g, dt) end
            look = lookPitch(g)
            if chase and look == 0.0 then g.view = clamp(g.view, CAM_GMIN, CAM_GMAX) end
            aim = clamp(g.view, -AIM_LIMIT, AIM_LIMIT)
        end
        local steep = abs(aim)
        local slope = (chase or steep <= A_LEVEL_BAND) and 0.0 or ((steep < A_LEVEL_BAND * 2.0 and (steep - A_LEVEL_BAND) * 2.0 or steep) * (aim < 0.0 and -RAD or RAD))
        if not chase and look ~= 0.0 then slope = (aim + look) * RAD end

        local swing = 0.0
        if heading ~= g.heading then
            swing = (((heading - g.heading + 540.0) % 360.0) - 180.0) * RAD
            g.heading = heading
        end
        if g.yawOf ~= heading then
            local h = heading * HALF_RAD
            local sz, cz = sin(h), cos(h)
            g.yawOf, g.yawS, g.yawC = heading, sz, cz
            local sh, ch = 2.0 * sz * cz, cz * cz - sz * sz
            f.fwdOf, f.fwdX, f.fwdY, f.rightX, f.rightY = heading, -sh, ch, ch, sh
        elseif f.fwdOf ~= heading then
            local sz, cz = g.yawS, g.yawC
            local sh, ch = 2.0 * sz * cz, cz * cz - sz * sz
            f.fwdOf, f.fwdX, f.fwdY, f.rightX, f.rightY = heading, -sh, ch, ch, sh
        end
        local sz, cz = g.yawS, g.yawC
        local fwdX, fwdY, rightX, rightY = f.fwdX, f.fwdY, f.rightX, f.rightY

        local flatSq = vx * vx + vy * vy
        local flatSpeed = flatSq > 0.0 and sqrt(flatSq) or 0.0
        local speed = vz == 0.0 and flatSpeed or sqrt(flatSq + vz * vz)
        local fade = (turned == 0.0 and look == 0.0) and 1.0 or max(0.0, 1.0 - (turned + abs(look)) / GRIP_FADE)
        local dragK = AIR_LINEAR + (AIR_SQUARE + (GM_CRUISE_AIR - AIR_SQUARE) * fade) * speed
        local dragX, dragY, dragZ = vx * dragK, vy * dragK, vz * dragK
        local k = 1.0 + (A_AUTHORITY - 1.0) * fade
        local tricking = fx ~= 0.0 or fy ~= 0.0 or abs(look) > 10.0 or turned > 0.01
        local carve = tricking and 0.0 or swing * A_CARVE
        if carve ~= 0.0 then
            local cs, cc = fastSinCos(carve)
            vx, vy = vx * cc - vy * cs, vx * cs + vy * cc
        end
        local level = slope == 0.0 and my or my * cos(slope)
        local lineX, lineY, lineZ = fwdX * (level * A_CRUISE), fwdY * (level * A_CRUISE), slope == 0.0 and 0.0 or my * sin(slope) * A_CRUISE
        local sideX, sideY = rightX * (mx * A_CRUISE), rightY * (mx * A_CRUISE)
        local askX, askY, askZ = lineX + sideX, lineY + sideY, lineZ
        local sizeSq = askX * askX + askY * askY + askZ * askZ
        if f.kb and A_KEY_EASE > 0.0 and sizeSq > MIN_ASK_SQ then
            local size = sqrt(sizeSq)
            local invSize = 1.0 / size
            local along = clamp((vx * askX + vy * askY + vz * askZ) * invSize, 0.0, A_CRUISE)
            g.ease = min(1.0, max(g.ease, sqrt(max(0.0, along - CREEP_CAP) / CREEP_SPAN)) + dt / A_KEY_EASE)
            local cap = CREEP_CAP + CREEP_SPAN * g.ease * g.ease
            if size > cap then
                local sc = cap * invSize
                lineX, lineY, lineZ = lineX * sc, lineY * sc, lineZ * sc
                sideX, sideY = sideX * sc, sideY * sc
            end
        else
            g.ease = 0.0
        end
        local throttle = iz == 0.0 and 0.0 or (iz > 0.0 and min(iz, 1.0) * A_CLIMB or max(iz, -1.0) * A_DESCENT)
        local wantZ = lineZ + throttle
        local low = 0.0
        if wantZ < 0.0 then
            local room = sqrt(2.0 * GM_PULL_OUT * max(f.agl + vz * 0.1 - A_FLOOR, 0.0))
            local settle = throttle < 0.0 and min(-throttle, 0.5 + f.agl * 0.8) or 0.0
            low = max(-A_CRUISE, -max(room, settle))
        end
        local fit = clamp(wantZ, low, A_CLIMB)
        if fit ~= wantZ and lineZ ~= 0.0 then
            local sc = clamp((fit - throttle) / lineZ, 0.0, 1.0)
            lineX, lineY, lineZ = lineX * sc, lineY * sc, lineZ * sc
        end
        askX, askY, askZ = lineX + sideX, lineY + sideY, lineZ
        local aimFlatX, aimFlatY
        if fx ~= 0.0 or fy ~= 0.0 then
            aimFlatX, aimFlatY = vx, vy
        else
            aimFlatX, aimFlatY = askX, askY
        end
        local eResp = fastExpNeg(A_RESPONSE * dt)
        local respRate = (1.0 - eResp) / dt
        local pullX = (aimFlatX - vx) * respRate + dragX
        local pullY = (aimFlatY - vy) * respRate + dragY
        local steer = abs(mx) > 0.05 or abs(my) > 0.05
        local limit = steer and A_TILT or (A_TILT * A_BRAKE * min(1.0, flatSpeed / FLARE_DEN))
        local invKG = 1.0 / (k * GRAVITY)
        local lp = -fastAtanDeg((pullX * fwdX + pullY * fwdY) * invKG)
        local lr = fastAtanDeg((pullX * rightX + pullY * rightY) * invKG)
        local lszSq = lp * lp + lr * lr
        if lszSq > limit * limit then
            local sc = limit / sqrt(lszSq)
            lp, lr = lp * sc, lr * sc
        end
        local pGoal = g.pitch + (lp - g.pitch) * fade
        local pGap = g.pitch - pGoal
        if abs(pGap) < 1e-5 and abs(g.pitchRate) < 1e-4 then
            g.pitch, g.pitchRate = pGoal, 0.0
        else
            local c = g.pitchRate + LEAN_SPRING * pGap
            local e = fastExpNeg(LEAN_SPRING * dt)
            local nx, nr = pGoal + (pGap + c * dt) * e, (g.pitchRate - LEAN_SPRING * c * dt) * e
            if abs(nx - pGoal) < 1e-5 and abs(nr) < 1e-4 then nx, nr = pGoal, 0.0 end
            g.pitch, g.pitchRate = nx, nr
        end
        local rGoal = g.roll + (lr - g.roll) * fade
        local rGap = g.roll - rGoal
        if abs(rGap) < 1e-5 and abs(g.rollRate) < 1e-4 then
            g.roll, g.rollRate = rGoal, 0.0
        else
            local c = g.rollRate + ROLL_SPRING * rGap
            local e = fastExpNeg(ROLL_SPRING * dt)
            local nx, nr = rGoal + (rGap + c * dt) * e, (g.rollRate - ROLL_SPRING * c * dt) * e
            if abs(nx - rGoal) < 1e-5 and abs(nr) < 1e-4 then nx, nr = rGoal, 0.0 end
            g.roll, g.rollRate = nx, nr
        end
        if not tricking then
            local rawRate = clamp(carve / dt, -12.0, 12.0)
            if g.rate ~= rawRate then
                g.rate = g.rate + (rawRate - g.rate) * (1.0 - fastExpNeg(dt * 20.0))
                if abs(g.rate) < 1e-5 and rawRate == 0.0 then g.rate = 0.0 end
            end
            local bank = (flatSpeed == 0.0 or g.rate == 0.0) and 0.0 or (-fastAtanDeg(flatSpeed * g.rate * invKG))
            if g.bank ~= bank then
                g.bank = g.bank + (bank - g.bank) * (1.0 - fastExpNeg(dt * 12.0))
                if abs(g.bank) < 1e-5 and bank == 0.0 then g.bank = 0.0 end
            end
        end

        local climb = clamp(askZ + throttle, low, A_CLIMB)
        local rise = (climb - vz) * respRate
        if rise > 0.0 then
            if rise > GM_RISE_MAX then rise = GM_RISE_MAX end
        else
            local minRise = -(vz > 0.0 and GRAVITY or A_DIVE_ACCEL)
            if rise < minRise then rise = minRise end
        end

        local sp, cp = fastSinCos(g.pitch * HALF_RAD)
        local sr1, cr1 = fastSinCos(g.roll * HALF_RAD)
        local q1x, q1y, q1z, q1w = composeQuat(sz, cz, sp, cp, sr1, cr1, g, look)
        local upX = 2.0 * (q1x * q1z + q1w * q1y)
        local upY = 2.0 * (q1y * q1z - q1w * q1x)
        local upZ = 1.0 - 2.0 * (q1x * q1x + q1y * q1y)
        local lift = GRAVITY + rise + dragZ
        local hold = clamp((upZ - 0.2) / (GM_FULL - 0.2), 0.0, 1.0)
        local power = clamp((upZ + 0.25) / 0.3, 0.0, 1.0)
        local wantThrust = clamp(lift / max(upZ, 0.05), 0.0, GM_THRUST_MAX) * power + GRAVITY * 0.15 * (1.0 - power)
        g.thrust = g.thrust + (wantThrust - g.thrust) * min(1.0, dt * 12.0)
        if abs(g.thrust - wantThrust) < 1e-4 then g.thrust = wantThrust end
        local assist = A_FLOAT * max(0.0, min(lift, GRAVITY + dragZ + max(0.0, -vz) * A_RESPONSE) - g.thrust * upZ) * (1.0 - hold)
        local pushX, pushY, pushZ = upX * (g.thrust * k), upY * (g.thrust * k), upZ * g.thrust
        local grip = A_GRIP * fade
        local gapX, gapY = pullX - pushX, pullY - pushY
        local gapSq = gapX * gapX + gapY * gapY
        if gapSq > grip * grip then
            local gs = grip / sqrt(gapSq)
            gapX, gapY = gapX * gs, gapY * gs
        end
        local accX = pushX + gapX - dragX
        local accY = pushY + gapY - dragY
        local accZ = pushZ + (assist - GRAVITY) - dragZ
        accZ = accZ + (rise - accZ) * fade
        vx, vy, vz = vx + accX * dt, vy + accY * dt, vz + accZ * dt

        if f.zone and not conf.ignoreNoFly then
            local ox, oy = pos.x - f.zone.x, pos.y - f.zone.y
            local olen = sqrt(ox * ox + oy * oy)
            if olen > 0.01 then
                ox, oy = ox / olen, oy / olen
                local inward = vx * ox + vy * oy
                if inward < 0.0 then vx, vy = vx - ox * inward, vy - oy * inward end
                vx, vy = vx + ox * (12.0 * dt), vy + oy * (12.0 * dt)
            end
        end
        if f.agl >= conf.maxAltitude and vz > 0.0 then vz = f.agl > conf.maxAltitude + 2.0 and -1.0 or 0.0 end
        local vSq = vx * vx + vy * vy + vz * vz
        if vSq > 6400.0 then
            local vs = 80.0 / sqrt(vSq)
            vx, vy, vz = vx * vs, vy * vs, vz * vs
            vSq = 6400.0
        end
        if abs(vx) < 1e-6 then vx = 0.0 end
        if abs(vy) < 1e-6 then vy = 0.0 end
        if abs(vz) < 1e-6 then vz = 0.0 end
        f.vx, f.vy, f.vz, f.velDirty = vx, vy, vz, true
        if not DC.session.race then
            if f.agl < 0.4 and iz < -0.5 and vSq < 1.0 then
                f.landTimer = f.landTimer + dt
                if f.landTimer > 0.5 then land(drone); return false end
            else
                f.landTimer = 0.0
            end
        end

        local diving = not chase and not tricking and my > 0.0 and slope < 0.0
        if diving or g.nose ~= 0.0 or g.noseRate ~= 0.0 then
            local noseGoal = 0.0
            if diving then
                local reach = clamp((sqrt(vSq) - 1.0) / NOSE_DEN, 0.0, 1.0)
                local path = atan(vz, max(sqrt(vx * vx + vy * vy), 0.01)) * DEG
                noseGoal = min(path, 0.0) * A_NOSE * reach * min(my, 1.0)
            end
            g.nose, g.noseRate = spring(g.nose, g.noseRate, noseGoal, dt, NOSE_SPRING)
            if not chase then
                local mount = clamp(g.nose, aim - CAM_GMAX, aim - CAM_GMIN)
                if mount ~= g.nose then g.nose, g.noseRate = mount, 0.0 end
            end
        end
        f.gimbal = chase and aim or aim - g.nose

        local roll = clamp(g.roll + g.bank, -GM_ROLL_LIMIT, GM_ROLL_LIMIT)
        local qx, qy, qz, qw
        if roll == g.roll and g.nose == 0.0 then
            qx, qy, qz, qw = q1x, q1y, q1z, q1w
        else
            local sr2, cr2 = fastSinCos(roll * HALF_RAD)
            qx, qy, qz, qw = composeQuat(sz, cz, sp, cp, sr2, cr2, g, look + g.nose)
        end

        local prevX, prevY, prevZ, prevW = g.qx, g.qy, g.qz, g.qw
        local qChanged = abs(prevX - qx) > 1e-6 or abs(prevY - qy) > 1e-6 or abs(prevZ - qz) > 1e-6 or abs(prevW - qw) > 1e-6
        local forced = f.touched or not g.px or frame >= (g.poseDue or 0)
        if forced then g.poseDue = frame + 15 end
        if forced or abs(g.px - qx) > 1e-6 or abs(g.py - qy) > 1e-6 or abs(g.pz - qz) > 1e-6 or abs(g.pw - qw) > 1e-6 then
            g.px, g.py, g.pz, g.pw = qx, qy, qz, qw
            setQuat(drone, qx, qy, qz, qw)
        end
        setVel(drone, vx, vy, vz)

        local avSkip = not forced and frame < (g.avDue or 0) and g.avx ~= nil
            and g.turnIdle and look == 0.0 and g.nose == 0.0
            and abs(g.pitchRate * RAD) < 0.15
            and abs((roll - (g.prevRoll or roll)) * RAD / dt) < 0.15
            and abs(g.avx) < 0.20 and abs(g.avy) < 0.20
            and abs((swing / dt) - g.avz) < 0.20
        g.prevRoll = roll
        if not avSkip then
            local sx, sy, sz = 0.0, 0.0, 0.0
            if qChanged then
                local dx = qx * prevW - qw * prevX - qy * prevZ + qz * prevY
                local dy = qy * prevW - qw * prevY + qx * prevZ - qz * prevX
                local dz = qz * prevW - qw * prevZ - qx * prevY + qy * prevX
                local dw = qw * prevW + qx * prevX + qy * prevY + qz * prevZ
                if dw < 0.0 then dx, dy, dz, dw = -dx, -dy, -dz, -dw end
                local s = sqrt(dx * dx + dy * dy + dz * dz)
                if s >= 1e-9 then
                    local sc = 2.0 * atan(s, dw) / s / dt
                    sx, sy, sz = dx * sc, dy * sc, dz * sc
                    local spSq = sx * sx + sy * sy + sz * sz
                    if spSq > 625.0 then
                        local inv = 25.0 / sqrt(spSq)
                        sx, sy, sz = sx * inv, sy * inv, sz * inv
                    end
                end
            end
            local still = sx == 0.0 and sy == 0.0 and sz == 0.0
            local avChanged = not g.avx or still ~= g.stillSent
                or abs(sx - g.avx) > 0.20 or abs(sy - g.avy) > 0.20 or abs(sz - g.avz) > 0.20
            if forced or avChanged or frame >= (g.avDue or 0) then
                g.stillSent = still
                g.avx, g.avy, g.avz = sx, sy, sz
                g.avDue = frame + 20
                setAngVel(drone, sx, sy, sz)
            end
        end
        if qChanged then
            g.qx, g.qy, g.qz, g.qw = qx, qy, qz, qw
            g.q = nil
        end
        if not chase then
            local lensShare = clamp(2.0 - steep * INV_LEVEL_BAND, 0.0, 1.0)
            g.lensPitch, g.lensPitchRate = spring(g.lensPitch, g.lensPitchRate, g.pitch * A_VIEW_PITCH * lensShare, dt, LENS_SPRING)
            g.lensRoll, g.lensRollRate = spring(g.lensRoll, g.lensRollRate, roll, dt, LENS_SPRING)
            local hlp = g.lensPitch * HALF_RAD
            local mx2, my2, mz2, mw2 = composeQuat(sz, cz, sin(hlp), cos(hlp), 0.0, 1.0, g, look + g.nose)
            local hg, hr = f.gimbal * HALF_RAD, g.lensRoll * HALF_RAD
            local sg, cg, sr, cr = sin(hg), cos(hg), sin(hr), cos(hr)
            local px2, py2, pz2, pw2 = mw2 * sg + mx2 * cg, my2 * cg + mz2 * sg, mz2 * cg - my2 * sg, mw2 * cg - mx2 * sg
            g.cam = vector4(px2 * cr - pz2 * sr, pw2 * sr + py2 * cr, pz2 * cr + px2 * sr, pw2 * cr - py2 * sr)
            g.camHdg = nil
        else
            g.cam = nil
        end
        f.pitch, f.roll, f.body = g.pitch, roll, heading
        return false
    end
end)()

local function deadstick(drone)
    local a = f.acro
    if a then
        if f.view == 'chase' then f.heading = a.chase % 360.0 end
        f.gimbal = a.gimbal
    end
    if f.glide then SetEntityAngularVelocity(drone, 0.0, 0.0, 0.0) end
    f.acro, f.recover, f.acquiring, f.glide = nil, nil, nil, nil
    releaseLock()
    motorsOn(drone, false)
    local mv = GetEntityVelocity(drone)
    f.vel, f.vx, f.vy, f.vz, f.velDirty = mv, mv.x, mv.y, mv.z, false
    f.rth, f.landing, f.takeoff, f.landTimer, f.boost, f.braking = nil, false, nil, 0.0, false, false
    f.falling = { since = U.now(), still = 0.0 }
    U.sound('lost')
end

local function fall(now, dt, drone, conf)
    local _, crashed = collide(drone, conf)
    if crashed then return end
    local measured = GetEntityVelocity(drone)
    f.vel = measured
    local drop = f.falling
    drop.still = #measured < 0.3 and drop.still + dt or 0.0
    if drop.still > 1.0 or now - drop.since > 10000 then
        f.falling = nil
        f.vel = vector3(0.0, 0.0, 0.0)
        FreezeEntityPosition(drone, true)
        f.status = 'landed'
    end
end

local flyNormal = (function()
    local sin, cos, sqrt, abs, min, max = math.sin, math.cos, math.sqrt, math.abs, math.min, math.max
    local hasCollided, setVel, setRot = HasEntityCollidedWithAnything, SetEntityVelocity, SetEntityRotation
    local RAD = math.pi / 180.0
    local CAM_GMIN, CAM_GMAX = C.camera.gimbalMin, C.camera.gimbalMax
    local S_RAD, S_MAR, S_LOOK = C.sensing.radius, C.sensing.margin, C.sensing.lookahead

    local function clamp(v, lo, hi)
        if v < lo then return lo end
        if v > hi then return hi end
        return v
    end

    local function brakeScalar(tvx, tvy, tvz, dx, dy, dz, result, px, py, pz, reach, decel)
        if not result or not result.hit then return tvx, tvy, tvz, false end
        local rc = result.coords
        local gap = (rc.x - px) * dx + (rc.y - py) * dy + (rc.z - pz) * dz
        if gap <= 0.0 or gap > reach then return tvx, tvy, tvz, false end
        local room = gap - S_RAD - S_MAR
        local allowed = room > 0.0 and sqrt(2.0 * decel * room) or room * 2.0
        local along = tvx * dx + tvy * dy + tvz * dz
        if along <= allowed then return tvx, tvy, tvz, false end
        local cut = along - allowed
        return tvx - dx * cut, tvy - dy * cut, tvz - dz * cut, true
    end

    return function(now, dt, drone, conf, input, pos)
        if hasCollided(drone) then
            local _, crashed = collide(drone, conf)
            if crashed then return true end
        else
            f.touched = false
        end

        if input.yaw ~= 0.0 then f.heading = (f.heading + input.yaw) % 360.0 end
        if input.tilt ~= 0.0 then f.gimbal = clamp(f.gimbal + input.tilt, CAM_GMIN, CAM_GMAX) end

        local vx, vy, vz
        if f.velDirty then
            vx, vy, vz = f.vx, f.vy, f.vz
        else
            local v0 = f.vel
            vx, vy, vz = v0.x, v0.y, v0.z
        end

        local heading = f.heading
        local bodyDiff = ((heading - f.body + 540.0) % 360.0) - 180.0
        local frame = f.frame or 0
        if not f.touched and not f.zone and input.x == 0.0 and input.y == 0.0 and input.z == 0.0
            and vx == 0.0 and vy == 0.0 and vz == 0.0 and abs(bodyDiff) < 0.01 then
            f.braking, f.ahead, f.above, f.landTimer = false, nil, nil, 0.0
            f.body = heading
            local drifted = not f.nhx or abs(pos.x - f.nhx) > 0.025 or abs(pos.y - f.nhy) > 0.025 or abs(pos.z - f.nhz) > 0.025
            local due = frame >= (f.nPoseDue or 0)
            if drifted or due then
                f.nhx, f.nhy, f.nhz = pos.x, pos.y, pos.z
                setVel(drone, 0.0, 0.0, 0.0)
            end
            if f.view == 'gimbal' then
                if due or f.nRotBody ~= heading or f.pitch ~= 0.0 or f.roll ~= 0.0 then
                    f.pitch, f.roll, f.nRotBody, f.nPoseDue = 0.0, 0.0, heading, frame + 20
                    setRot(drone, 0.0, 0.0, heading + 0.0, 2, true)
                end
            else
                if due or frame % 3 == 0 then
                    if due then f.nPoseDue = frame + 20 end
                    local t = now * 0.001
                    local k = min(1.0, dt * 15.0)
                    f.pitch = f.pitch + (sin(t * 1.7) * 0.4 - f.pitch) * k
                    f.roll = f.roll + (sin(t * 1.3) * 0.4 - f.roll) * k
                    f.nRotBody = heading
                    setRot(drone, f.pitch + 0.0, f.roll + 0.0, heading + 0.0, 2, true)
                end
            end
            return false
        end
        f.nhx = nil

        if f.fwdOf ~= heading then
            local h = heading * RAD
            local sh, ch = sin(h), cos(h)
            f.fwdOf, f.fwdX, f.fwdY, f.rightX, f.rightY = heading, -sh, ch, ch, sh
        end
        local fwdX, fwdY, rightX, rightY = f.fwdX, f.fwdY, f.rightX, f.rightY
        local sp = conf.speeds[f.boost and 'sport' or f.mode]
        local shor = sp.horizontal
        local tvx = (fwdX * input.y + rightX * input.x) * shor
        local tvy = (fwdY * input.y + rightY * input.x) * shor
        local tvz = input.z * sp.vertical

        local px, py, pz = pos.x, pos.y, pos.z
        if f.zone and not conf.ignoreNoFly then
            local ox, oy = px - f.zone.x, py - f.zone.y
            local olen = sqrt(ox * ox + oy * oy)
            if olen > 0.01 then
                ox, oy = ox / olen, oy / olen
                local inward = tvx * ox + tvy * oy
                if inward < 0.0 then tvx, tvy = tvx - ox * inward, tvy - oy * inward end
                tvx, tvy = tvx + ox * 6.0, tvy + oy * 6.0
            end
        end
        if f.agl >= conf.maxAltitude and tvz > 0.0 then
            tvz = f.agl > conf.maxAltitude + 2.0 and -1.0 or 0.0
        end

        f.braking = false
        local accel = sp.accel
        if conf.sensing then
            local decel = accel * 1.6
            local hx, hy = tvx, tvy
            local hSq = hx * hx + hy * hy
            if hSq < 0.0025 then
                hx, hy = vx, vy
                hSq = hx * hx + hy * hy
            end
            if hSq > 0.0025 then
                local speed = sqrt(hSq)
                local inv = 1.0 / speed
                local dx, dy = hx * inv, hy * inv
                local reach = S_MAR + S_RAD + speed * S_LOOK + hSq / (2.0 * decel)
                local res = Autopilot.probeScalar(f.aheadProbe, now, 50, px, py, pz, px + dx * reach, py + dy * reach, pz, SOLID, drone, S_RAD)
                if res then f.ahead = res end
                local braked
                tvx, tvy, tvz, braked = brakeScalar(tvx, tvy, tvz, dx, dy, 0.0, f.ahead, px, py, pz, reach, decel)
                f.braking = braked
            else
                f.ahead = nil
            end
            if tvz > 0.3 then
                local vDecel = accel * 1.4
                local reach = S_MAR + S_RAD + tvz * S_LOOK + tvz * tvz / (2.0 * vDecel)
                local res = Autopilot.probeScalar(f.aboveProbe, now, 50, px, py, pz, px, py, pz + reach, SOLID, drone, S_RAD)
                if res then f.above = res end
                local braked
                tvx, tvy, tvz, braked = brakeScalar(tvx, tvy, tvz, 0.0, 0.0, 1.0, f.above, px, py, pz, reach, vDecel)
                if braked then f.braking = true end
            else
                f.above = nil
            end
        end

        local tvHsq = tvx * tvx + tvy * tvy
        local vHsq = vx * vx + vy * vy
        local hStep = (tvHsq < vHsq and accel * 1.6 or accel) * dt
        local dHx, dHy = tvx - vx, tvy - vy
        local dHsq = dHx * dHx + dHy * dHy
        if dHsq <= hStep * hStep or dHsq == 0.0 then
            vx, vy = tvx, tvy
        else
            local sc = hStep / sqrt(dHsq)
            vx, vy = vx + dHx * sc, vy + dHy * sc
        end
        local vStep = accel * 1.4 * dt
        local dVz = tvz - vz
        if dVz > vStep then dVz = vStep elseif dVz < -vStep then dVz = -vStep end
        vz = vz + dVz
        if abs(vx) < 1e-6 then vx = 0.0 end
        if abs(vy) < 1e-6 then vy = 0.0 end
        if abs(vz) < 1e-6 then vz = 0.0 end
        f.vx, f.vy, f.vz, f.velDirty = vx, vy, vz, true

        if f.agl < 0.4 and input.z < -0.5 and (vx * vx + vy * vy) < 1.0 then
            f.landTimer = f.landTimer + dt
            if f.landTimer > 0.5 then land(drone); return false end
        else
            f.landTimer = 0.0
        end

        if abs(bodyDiff) < 0.005 then
            f.body = heading
        else
            f.body = f.body + bodyDiff * min(1.0, dt * 8.0)
        end
        local along = clamp((vx * fwdX + vy * fwdY) / shor, -1.0, 1.0)
        local side = clamp((vx * rightX + vy * rightY) / shor, -1.0, 1.0)
        local t = now * 0.001
        local lk = min(1.0, dt * 5.0)
        f.pitch = f.pitch + (-along * sp.tilt + sin(t * 1.7) * 0.4 - f.pitch) * lk
        f.roll = f.roll + (side * sp.tilt + sin(t * 1.3) * 0.4 - f.roll) * lk
        f.nRotBody = f.body
        setRot(drone, f.pitch + 0.0, f.roll + 0.0, f.body + 0.0, 2, true)
        setVel(drone, vx + 0.0, vy + 0.0, vz + 0.0)
        return false
    end
end)()

local function fly(now, dt, drone, conf, input, pos, pf, busyFrame)
    pos = pos or GetEntityCoords(drone)
    local s = DC.session
    local gp = f.groundProbe
    local stUsed = false
    if gp.handle or gp.drone ~= drone or not gp.z or (not busyFrame and now >= (gp.next or 0)) then
        local hadHandle = gp.handle ~= nil
        if pf then PF.on('cxdrone:fly.ground') end
        local ground = Autopilot.ground(gp, now, drone, pos, busyFrame)
        if pf then PF.off() end
        if not hadHandle and gp.handle ~= nil then stUsed = true end
        if ground then f.agl = ground end
    else
        local agl = pos.z - gp.rest - gp.z
        f.agl = agl > 0.0 and agl or 0.0
    end
    if f.glide and f.motors and s.battery > 0.0 and not f.falling and not f.takeoff and not f.rth and not f.landing and not f.lostSince and not f.lock and not f.cine and not f.acro and not s.race then
        if f.collision ~= true then P.col.set(drone, true) end
        if input.yaw ~= 0.0 then f.heading = (f.heading + input.yaw) % 360.0 end
        if input.tilt ~= 0.0 or f.view ~= 'chase' then glideLook(f.glide, input.tilt, now) end
        if pf then PF.on('cxdrone:fly.glide') end
        local crashed = flyGlide(now, dt, drone, conf, input, pos)
        if pf then PF.off() end
        if crashed then return stUsed end
        local lp = f.lightPitch
        if lp ~= f.gimbal then
            local tr = C.spotlight.traverse
            local want = f.gimbal
            if want < tr.min then want = tr.min elseif want > tr.max then want = tr.max end
            if lp ~= want then aimLight(dt) end
        end
        if not busyFrame and now >= (f.drainAt or 0) then drainBattery(now, conf) end
        return stUsed
    end
    if not f.acro and not f.glide and f.motors and s.battery > 0.0 and not f.falling and not f.takeoff and not f.rth and not f.landing and not f.lostSince and not f.lock and not f.cine and not f.recover and not f.pendingAcro and not s.race then
        if f.collision ~= true then P.col.set(drone, true) end
        local crashed = flyNormal(now, dt, drone, conf, input, pos)
        if crashed then return stUsed end
        local lp = f.lightPitch
        if lp ~= f.gimbal then
            local tr = C.spotlight.traverse
            local want = f.gimbal
            if want < tr.min then want = tr.min elseif want > tr.max then want = tr.max end
            if lp ~= want then aimLight(dt) end
        end
        if not busyFrame and now >= (f.drainAt or 0) then drainBattery(now, conf) end
        return stUsed
    end
    if f.velDirty then f.vel = vector3(f.vx, f.vy, f.vz); f.velDirty = false end
    if s.battery <= 0.0 and f.motors then
        if f.agl < 0.4 and not f.acro then land(drone) else deadstick(drone) end
    end
    if f.falling then P.col.set(drone, true); fall(now, dt, drone, conf); return stUsed end
    if (f.acro or f.glide) and (f.rth or f.landing or f.lostSince or not f.motors) then exitAcro(drone); exitGlide(drone) end
    if s.race and f.motors and not f.takeoff then holdRaceAcro(drone) elseif f.pendingAcro then settlePendingAcro(drone, conf) end
    local wantCol = not (f.takeoff or f.landing or (f.rth and (f.rth.veh or f.rth.descending)))
    if f.collision ~= wantCol then P.col.set(drone, wantCol) end

    if f.lock then
        if pf then PF.on('cxdrone:fly.lock') end
        stepLock(now, drone, conf)
        if pf then PF.off() end
    end
    local c = f.cine
    if f.lock then
        local aim, rate = lockAim(now), 6.0
        if c then
            rate = C.cinematic.aim
            aim = aim + (subjectVel(dt) - f.vel) * (1.0 / rate)
        end
        local d = aim - (pos + gimbalOffset())
        local horizontal = math.sqrt(d.x * d.x + d.y * d.y)
        local wantYaw = U.heading(d.x, d.y)
        local wantPitch = math.deg(math.atan(d.z, math.max(horizontal, 0.01)))
        if c then
            local reach = C.cinematic.framing
            c.fx = D.clamp(c.fx + input.yaw, -reach.yaw, reach.yaw)
            c.fy = D.clamp(c.fy + input.tilt, -reach.pitch, reach.pitch)
            wantYaw, wantPitch = wantYaw + c.fx, wantPitch + c.fy
        end
        f.heading = f.heading + U.angleDelta(f.heading, wantYaw) * math.min(1.0, dt * rate)
        f.gimbal = lerp(f.gimbal, D.clamp(wantPitch, C.camera.gimbalMin, C.camera.gimbalMax), dt * rate)
    elseif c and s.battery > 0.0 then
        local rate = C.cinematic.look
        if f.rth then c.yaw, c.tilt = f.heading, f.gimbal end
        c.yaw = (c.yaw + input.yaw) % 360.0
        c.tilt = D.clamp(c.tilt + input.tilt, C.camera.gimbalMin, C.camera.gimbalMax)
        f.heading = (f.heading + U.angleDelta(f.heading, c.yaw) * math.min(1.0, dt * rate)) % 360.0
        f.gimbal = lerp(f.gimbal, c.tilt, dt * rate)
    elseif not f.acro and s.battery > 0.0 then
        if input.yaw ~= 0.0 then f.heading = (f.heading + input.yaw) % 360.0 end
        if f.glide then
            if input.tilt ~= 0.0 or f.view ~= 'chase' then glideLook(f.glide, input.tilt, now) end
        elseif input.tilt ~= 0.0 then
            f.gimbal = D.clamp(f.gimbal + input.tilt, C.camera.gimbalMin, C.camera.gimbalMax)
        end
    end

    if f.lostSince and not (f.rth and f.rth.forced) and not f.landing then input = IDLE end

    if not f.motors then
        if s.state ~= 'crashed' and input.z > 0.5 and s.battery > 0.0 then
            f.takeoff = { at = now }
            P.col.set(drone, false)
            motorsOn(drone, true)
            f.status = 'starting'
            s.state = 'flying'
            TriggerServerEvent(RESOURCE .. ':pilot', { on = true, flying = true })
            U.sound('start')
        end
    elseif f.takeoff then
        local elapsed = now - f.takeoff.at
        local ride = f.takeoff.ride
        if f.takeoff.veh then DroneDock.ghost(f.takeoff.veh, drone) end
        if ride and elapsed < 0 and DoesEntityExist(ride.veh) then
            local deck = DroneCarrier.padWorld(ride.veh, ride.cfg, ride.rest)
            if deck then SetEntityCoordsNoOffset(drone, deck.x, deck.y, U.F(deck.z + 0.05), false, false, false) end
        end
        local needClimb = f.takeoff.targetZ and (pos.z < f.takeoff.targetZ) or (f.agl < C.flight.takeoffHeight)
        if elapsed < 1000 then
            f.vel = vector3(0.0, 0.0, 0.0)
        elseif needClimb and elapsed < 5000 then
            f.status = 'flying'
            f.vel = vector3(0.0, 0.0, 1.6)
        else
            f.takeoff = nil
            P.col.sync(drone)
        end
    elseif f.acro then
        if pf then PF.on('cxdrone:fly.acro') end
        local crashed = flyAcro(dt, drone, conf, input, pos)
        if pf then PF.off() end
        if crashed then return end
    elseif f.glide then
        if pf then PF.on('cxdrone:fly.glide') end
        local crashed = flyGlide(now, dt, drone, conf, input, pos)
        if pf then PF.off() end
        if crashed then return end
    else
        if pf then PF.on('cxdrone:fly.collide') end
        local _, crashed = collide(drone, conf)
        if pf then PF.off() end
        if crashed then return end
        if pf then PF.on('cxdrone:fly.target') end
        local tv = flightTarget(dt, input, drone, pos, conf)
        if pf then PF.off() end
        if f.motors then
            local accel = speeds().accel
            if c then
                if f.rth or f.landing then
                    c.tv = tv
                else
                    local shooting = f.lock and c.shot and c.shot.name ~= 'track'
                    local ease = math.max(shooting and C.cinematic.ease * 0.4 or C.cinematic.ease, 0.01)
                    c.tv = c.tv + (tv - c.tv) * (1.0 - math.exp(-dt / ease))
                    tv = c.tv
                    if shooting then accel = math.max(accel, C.cinematic.accel) end
                end
            end
            if (f.rth and f.rth.veh) or f.landing then
                f.braking, f.ahead, f.above = false, nil, nil
            else
                if pf then PF.on('cxdrone:fly.sense') end
                tv = sense(now, tv, drone, pos, conf)
                if pf then PF.off() end
            end
            local horizontal = approach(flat(f.vel), flat(tv), (#flat(tv) < #flat(f.vel) and accel * 1.6 or accel) * dt)
            local vertical = f.vel.z + D.clamp(tv.z - f.vel.z, -accel * 1.4 * dt, accel * 1.4 * dt)
            f.vel = vector3(horizontal.x, horizontal.y, vertical)
            if f.agl < 0.4 and input.z < -0.5 and #horizontal < 1.0 and not f.rth then
                f.landTimer = f.landTimer + dt
                if f.landTimer > 0.5 then land(drone) end
            else
                f.landTimer = 0.0
            end
        end
    end

    local lp = f.lightPitch
    if lp ~= f.gimbal then
        local tr = C.spotlight.traverse
        local want = f.gimbal
        if want < tr.min then want = tr.min elseif want > tr.max then want = tr.max end
        if lp ~= want then aimLight(dt) end
    end

    if f.motors and not (f.acro or f.glide) then
        if pf then PF.on('cxdrone:fly.pose') end
        f.body = f.body + U.angleDelta(f.body, f.heading) * math.min(1.0, dt * 8.0)
        local r = f.recover
        if r then
            local level = U.qyaw(f.body)
            local k = 1.0 - math.exp(-dt * 6.0)
            r.q = U.qslerp(r.q, level, k)
            r.tilt = r.tilt + (f.gimbal - r.tilt) * k
            if now >= r.ends or (U.qangle(r.q, level) < 2.0 and math.abs(f.gimbal - r.tilt) < 1.0) then
                f.recover = nil
                SetEntityRotation(drone, 0.0, 0.0, U.F(f.body), 2, true)
            else
                SetEntityQuaternion(drone, U.F(r.q.x), U.F(r.q.y), U.F(r.q.z), U.F(r.q.w))
            end
        else
            local sp = speeds()
            local fwd, right = forward(f.heading)
            local along = (f.vel.x * fwd.x + f.vel.y * fwd.y) / sp.horizontal
            local side = (f.vel.x * right.x + f.vel.y * right.y) / sp.horizontal
            local t = now / 1000.0
            f.pitch = lerp(f.pitch, -D.clamp(along, -1.0, 1.0) * sp.tilt + math.sin(t * 1.7) * 0.4, dt * 5.0)
            f.roll = lerp(f.roll, D.clamp(side, -1.0, 1.0) * sp.tilt + math.sin(t * 1.3) * 0.4, dt * 5.0)
            SetEntityRotation(drone, U.F(f.pitch), U.F(f.roll), U.F(f.body), 2, true)
        end
        SetEntityVelocity(drone, U.F(f.vel.x), U.F(f.vel.y), U.F(f.vel.z))
        if pf then PF.off() end
    end
    if s.battery <= 0.0 or (not busyFrame and now >= (f.drainAt or 0)) then drainBattery(now, conf) end
    return stUsed
end

local function link(now, drone, conf, pos)
    local s = DC.session
    local ped = PlayerPedId()
    pos = pos or GetEntityCoords(drone)

    if IsEntityInWater(drone) and GetEntitySubmergedLevel(drone) > 0.3 then crash(drone, 'water'); return end
    local eng = GetVehicleEngineHealth(drone)
    if IsEntityDead(drone) or eng <= 0.0 then crash(drone, 'destroyed'); return end
    local body = GetVehicleBodyHealth(drone)
    if eng < 1000.0 then
        if body > 0.0 then
            body = math.max(0.0, body - (1000.0 - eng))
            SetVehicleBodyHealth(drone, body + 0.0)
        end
        SetVehicleEngineHealth(drone, 1000.0)
        eng = 1000.0
    end
    if body <= 0.0 then crash(drone, 'destroyed'); return end
    f.health = body + eng

    if f.motors and not GetIsVehicleEngineRunning(drone) then SetVehicleEngineOn(drone, true, true, true) end
    if f.motors and IsEntityPositionFrozen(drone) then FreezeEntityPosition(drone, false) end

    if not NetworkHasControlOfEntity(drone) then
        NetworkRequestControlOfEntity(drone)
        f.noControl = f.noControl or now
        if now - f.noControl > 2500 then return 'control' end
    else
        f.noControl = nil
    end

    local pedPos = GetEntityCoords(ped)
    local px, py, pz = pedPos.x, pedPos.y, pedPos.z
    local dpx, dpy, dpz = pos.x - px, pos.y - py, pos.z - pz
    f.distance = math.sqrt(dpx * dpx + dpy * dpy + dpz * dpz)
    if f.distance < 4.0 then SetEntityNoCollisionEntity(drone, ped, true) end
    if conf.ignoreNoFly or s.race then
        f.zone = nil
    elseif not f.nfX or (pos.x - f.nfX) * (pos.x - f.nfX) + (pos.y - f.nfY) * (pos.y - f.nfY) > 25.0 then
        f.nfX, f.nfY = pos.x, pos.y
        f.zone = D.noFly(pos.x, pos.y)
    end
    local pedMoved = not f.pedX or (px - f.pedX) * (px - f.pedX) + (py - f.pedY) * (py - f.pedY) + (pz - f.pedZ) * (pz - f.pedZ) > 0.0025
    if s.carrier and DroneCarrier then
        f.home = Autopilot.home()
    elseif pedMoved or not f.home then
        local pfwd = GetEntityForwardVector(ped)
        f.home = vector3(px + pfwd.x * 1.6, py + pfwd.y * 1.6, pz)
    end
    if pedMoved or not f.headX then
        local head = GetPedBoneCoords(ped, 31086, 0.0, 0.0, 0.0)
        f.headX, f.headY, f.headZ = head.x, head.y, head.z
        f.pedX, f.pedY, f.pedZ = px, py, pz
    end

    local los = Autopilot.probeScalar(f.losProbe, now, 500, f.headX, f.headY, f.headZ, pos.x, pos.y, pos.z, 1 | 16, ped)
    if los then
        local lc = los.coords
        local lx, ly, lz = lc.x - pos.x, lc.y - pos.y, lc.z - pos.z
        f.obstructed = los.hit and (lx * lx + ly * ly + lz * lz) > 2.25
    end
    f.quality = s.race and 1.0 or D.signal(f.distance, conf.range, f.obstructed)
    f.bars = D.bars(f.quality)
    if f.quality <= 0.0 then
        f.lostSince = f.lostSince or now
        if now - f.lostSince > C.signal.lostGraceSeconds * 1000 and f.motors and not f.lostActed then
            f.lostActed = true
            return 'lost'
        end
    elseif f.quality > 0.15 then
        if f.lostSince and f.rth and f.rth.reason == 'signal' then f.rth.forced = false end
        f.lostSince, f.lostActed = nil, false
    end

    if s.battery > C.battery.returnAt then f.lowReturned = false end
    if f.motors and s.battery <= C.battery.returnAt and not f.lowReturned and s.battery > 0.0 then
        f.lowReturned = true
        return 'battery'
    end
end

local function slowDrone(now, drone, conf, pos)
    local event = link(now, drone, conf, pos)
    if f.ending then return end
    if event == 'control' then P.stop('control'); U.notify('notify.control'); return end
    if event == 'lost' then
        local action = C.signal.onLost
        if action == 'hover' then P.stop('lost'); U.notify('notify.lost'); return
        elseif action == 'land' then
            if filming() then releaseLock() end
            f.landing, f.rth = true, nil
        else startReturn(true, 'signal') end
    elseif event == 'battery' then
        startReturn(false, 'battery')
    end
end

local function slowPed(now)
    local ped = PlayerPedId()
    local hp = GetEntityHealth(ped)
    local pedHealth = hp + GetPedArmour(ped)
    local isDown = hp <= 101 or IsEntityDead(ped)
    if filming() then
        if isDown then P.stop('pilot'); return end
        if not f.motors then releaseLock() end
        f.pedHealth = pedHealth
        setFuzz(f.lostSince and 0.9 or (f.quality < 0.5 and (0.5 - f.quality) * 1.4 or 0.0))
        return
    end
    if isDown or (IsPedInAnyVehicle(ped, true) and not P.inCarrier(ped)) or IsPedSwimming(ped) then P.stop('pilot'); return end
    if (IsPedRagdoll(ped) or (C.flight.pilotHitDropsLink and not (DC.session and DC.session.race) and pedHealth < f.pedHealth)) then
        P.stop('pilot_hit')
        U.notify('notify.pilotHit')
        return
    end
    f.pedHealth = pedHealth
    if now >= f.nextAnim then
        if not P.inCarrier(ped) then playPilotAnim(ped) end
        f.nextAnim = now + 800
    end
    setFuzz(f.lostSince and 0.9 or (f.quality < 0.5 and (0.5 - f.quality) * 1.4 or 0.0))
end

local function rangefind(now, drone, pos, busyFrame)
    if f.lock or f.acro or f.cine or f.view ~= 'gimbal' then f.range, f.rangePoint = nil, nil; return false end
    local probe = f.rangeProbe
    if not probe.handle and (busyFrame or now < (probe.next or 0)) then return false end
    local p = pos or f.pos
    local fx, fy, fz
    if f.camOffX then
        fx, fy, fz = p.x + f.camOffX, p.y + f.camOffY, p.z + f.camOffZ
    else
        local from = p + gimbalOffset()
        fx, fy, fz = from.x, from.y, from.z
    end
    local dx, dy, dz
    if f.camDirX then
        dx, dy, dz = f.camDirX, f.camDirY, f.camDirZ
    else
        local d = cameraDirection()
        dx, dy, dz = d.x, d.y, d.z
    end
    local had = probe.handle ~= nil
    local interval = 250
    if not had and probe.lx then
        local dpx, dpy, dpz = fx - probe.lx, fy - probe.ly, fz - probe.lz
        local ddx, ddy, ddz = dx - probe.dx, dy - probe.dy, dz - probe.dz
        if dpx * dpx + dpy * dpy + dpz * dpz < 0.01 and ddx * ddx + ddy * ddy + ddz * ddz < 0.00001 then
            interval = 1000
        end
    end
    local result = Autopilot.probeScalar(probe, now, interval, fx, fy, fz, fx + dx * 1000.0, fy + dy * 1000.0, fz + dz * 1000.0, SEE, drone)
    local launched = not had and probe.handle ~= nil
    if launched then probe.lx, probe.ly, probe.lz, probe.dx, probe.dy, probe.dz = fx, fy, fz, dx, dy, dz end
    if not result then return launched end
    if result.hit then
        local rc = result.coords
        local rx, ry, rz = rc.x - fx, rc.y - fy, rc.z - fz
        f.range, f.rangePoint = math.sqrt(rx * rx + ry * ry + rz * rz), rc
    else
        f.range, f.rangePoint = nil, nil
    end
    return launched
end

local function clearance(now, drone, busyFrame)
    local vx, vy, vz
    if f.velDirty then
        vx, vy, vz = f.vx, f.vy, f.vz
    else
        local v = f.vel
        vx, vy, vz = v.x, v.y, v.z
    end
    local flatSq = vx * vx + vy * vy
    if not f.motors or f.falling or flatSq < 1.0 then f.clearance = nil; return end
    local probe = f.clearProbe
    if not probe.handle and (busyFrame or now < (probe.next or 0)) then return end
    local speed = math.sqrt(flatSq + vz * vz)
    local radius = (f.clearance and f.clearance < 15.0) and C.sensing.radius or nil
    local reach = speed * 2.0
    if reach < 8.0 then reach = 8.0 elseif reach > 45.0 then reach = 45.0 end
    local sc = reach / speed
    local p = f.pos
    local interval = f.clearance and 150 or 500
    local result = Autopilot.probeScalar(probe, now, interval, p.x, p.y, p.z, p.x + vx * sc, p.y + vy * sc, p.z + vz * sc, SEE, drone, radius)
    if not result then return end
    if result.hit then
        local rc = result.coords
        local dx, dy, dz = rc.x - p.x, rc.y - p.y, rc.z - p.z
        local gap = math.sqrt(dx * dx + dy * dy + dz * dz) - (radius or 0.0)
        f.clearance, f.clearanceAt = gap > 0.0 and gap or 0.0, now
    elseif not f.clearanceAt or now - f.clearanceAt > 300 then
        f.clearance = nil
    end
end

local blocked = (function()
    local sqrt = math.sqrt
    local getShape = GetShapeTestResult
    local startLos = StartShapeTestLosProbe

    return function(now, drone, fx, fy, fz, tx, ty, tz, pf, busyFrame)
        local guard = f.camGuard
        if guard and not guard.losHandle and not guard.hitDist and now >= (guard.hitUntil or 0) and now < guard.nextLos and guard.rfx then
            local dfx, dfy, dfz = fx - guard.rfx, fy - guard.rfy, fz - guard.rfz
            local dtx, dty, dtz = tx - guard.rtx, ty - guard.rty, tz - guard.rtz
            if dfx * dfx + dfy * dfy + dfz * dfz <= 0.0004 and dtx * dtx + dty * dty + dtz * dtz <= 0.0004 then
                return nil, false
            end
        end
        if not guard then
            guard = { nextLos = 0, hitUntil = 0 }
            f.camGuard = guard
        end
        local near = guard.hitDist ~= nil or now < guard.hitUntil
        if not guard.losHandle and (now < guard.nextLos or (busyFrame and not near)) then
            return guard.hitDist, false
        end
        if pf then PF.on('cxdrone:camera.probe') end
        if guard.losHandle then
            local status, hit, coords = getShape(guard.losHandle)
            if status ~= 1 then guard.losHandle = nil end
            if status == 2 then
                if hit == 1 or hit == true then
                    local hx, hy, hz = coords.x - guard.lfx, coords.y - guard.lfy, coords.z - guard.lfz
                    guard.hitDist = sqrt(hx * hx + hy * hy + hz * hz)
                    guard.hitUntil = now + 400
                    near = true
                else
                    guard.hitDist = nil
                end
            end
        end
        local launched = false
        if not guard.losHandle and now >= guard.nextLos and (near or not busyFrame) then
            local vx, vy, vz
            if f.velDirty then
                vx, vy, vz = f.vx, f.vy, f.vz
            else
                local v = f.vel
                vx, vy, vz = v.x, v.y, v.z
            end
            local speedSq = vx * vx + vy * vy + vz * vz
            local rayMoved = not guard.rfx
                or (fx - guard.rfx) * (fx - guard.rfx) + (fy - guard.rfy) * (fy - guard.rfy) + (fz - guard.rfz) * (fz - guard.rfz) > 0.0004
                or (tx - guard.rtx) * (tx - guard.rtx) + (ty - guard.rty) * (ty - guard.rty) + (tz - guard.rtz) * (tz - guard.rtz) > 0.0004
            local still = speedSq < 0.01 and not rayMoved
            guard.losHandle = startLos(fx, fy, fz, tx, ty, tz, CAMERA, drone, 7)
            guard.lfx, guard.lfy, guard.lfz = fx, fy, fz
            guard.rfx, guard.rfy, guard.rfz, guard.rtx, guard.rty, guard.rtz = fx, fy, fz, tx, ty, tz
            if near then
                guard.nextLos = now + 50
            elseif still then
                guard.nextLos = now + 1000
            else
                guard.nextLos = now + (speedSq > 225.0 and 110 or 160)
            end
            launched = true
        end
        if pf then PF.off() end
        return guard.hitDist, launched
    end
end)()

local function easeLens(dt)
    local l = f.lens
    l.pitch, l.pitchRate = spring(l.pitch, l.pitchRate, 0.0, dt, LENS_SPRING)
    l.roll, l.rollRate = spring(l.roll, l.rollRate, 0.0, dt, LENS_SPRING)
    if math.abs(l.pitch) + math.abs(l.roll) < 0.05 and math.abs(l.pitchRate) + math.abs(l.rollRate) < 0.05 then
        f.lens = nil
        aimCam(f.gimbal, f.heading)
        return
    end
    local lean = U.qmul(U.qturn(vector3(math.rad(l.pitch), 0.0, 0.0)), U.qturn(vector3(0.0, math.rad(l.roll), 0.0)))
    l.cam = U.qmul(U.qmul(U.qyaw(f.heading), lean), U.qturn(vector3(math.rad(f.gimbal), 0.0, 0.0)))
    local pitch, roll, yaw = U.euler(l.cam)
    f.camPitch = nil
    SetCamRot(f.cam, U.F(pitch), U.F(roll), U.F(yaw), 2)
end

local camera = (function()
    local abs, max, sqrt, sin, cos, rad, deg, atan = math.abs, math.max, math.sqrt, math.sin, math.cos, math.rad, math.deg, math.atan
    local setFov, attachEntity = SetCamFov, AttachCamToEntity
    local RAD = math.pi / 180.0
    local CAM_OX, CAM_OY, CAM_OZ = C.camera.offset.x, C.camera.offset.y, C.camera.offset.z
    local CHASE_DIST, CHASE_HEIGHT = C.camera.chase.distance, C.camera.chase.height
    local CHASE_LEN = sqrt(CHASE_DIST * CHASE_DIST + CHASE_HEIGHT * CHASE_HEIGHT)
    local CHASE_SCALE = (CHASE_LEN + 0.3) / CHASE_LEN
    return function(now, dt, drone, pos, pf, busyFrame)
        if not f.cam then return false end
        local wantFov = C.camera.fov / f.zoom
        if abs(f.fov - wantFov) >= 0.0005 then
            f.fov = lerp(f.fov, wantFov, dt * (f.cine and C.cinematic.zoom or 8.0))
        else
            f.fov = wantFov
        end
        if not f.camFov or abs(f.camFov - f.fov) >= 0.001 then
            f.camFov = f.fov
            setFov(f.cam, f.fov + 0.0)
        end
        local centre = pos or GetEntityCoords(drone)
        local cx, cy, cz = centre.x, centre.y, centre.z
        f.tucked = false
        local pose = f.acro and f.acro.q or (f.recover and f.recover.q)
        local tilt = f.acro and acroTilt() or (f.recover and f.recover.tilt)
        local hard = pose ~= nil and f.view == 'gimbal'
        if hard or f.view ~= 'gimbal' then f.lens = nil end
        if hard ~= f.hardCam then
            DetachCam(f.cam)
            f.hardCam = hard
            f.camView, f.camRel, f.camAt, f.camAtX, f.camPitch, f.lastChaseHdg, f.camLastQ = nil, nil, nil, nil, nil, nil, nil
        end
        local stUsed = false
        if hard then
            f.camView, f.camRel = 'hard', false
            local o = C.camera.offset
            local reach = U.qrot(pose, vector3(o.x, o.y, o.z)) + acroLook(pose, tilt) * CLEAR
            local length = #reach
            local hit
            if length > 0.001 then
                hit, stUsed = blocked(now, drone, cx, cy, cz, cx + reach.x, cy + reach.y, cz + reach.z, pf, busyFrame)
            end
            local scale = 1.0
            if hit then
                scale = max(0.0, hit - CLEAR) / length
                f.tucked = true
            end
            HardAttachCamToEntity(f.cam, drone, U.F(tilt), 0.0, 0.0, U.F(o.x * scale), U.F(o.y * scale), U.F(o.z * scale), true)
        elseif f.view == 'gimbal' then
            local g = f.glide
            local guard = f.camGuard
            local hit = guard and guard.hitDist or nil
            local needProbe = not guard or guard.losHandle ~= nil
                or (now >= guard.nextLos and ((hit ~= nil or now < guard.hitUntil) or not busyFrame))
            if f.camView == 'gimbal' and not needProbe and not g and not f.lens and not hit
                and f.bodyOf == f.body and f.dirGmb == f.gimbal and f.dirHdg == f.heading
                and f.camAtX and f.camPitch then
                return false
            end
            local offX, offY, offZ
            if g then
                local qx, qy, qz, qw = g.qx, g.qy, g.qz, g.qw
                local tx = 2.0 * (qy * CAM_OZ - qz * CAM_OY)
                local ty = 2.0 * (qz * CAM_OX - qx * CAM_OZ)
                local tz = 2.0 * (qx * CAM_OY - qy * CAM_OX)
                offX = CAM_OX + qw * tx + (qy * tz - qz * ty)
                offY = CAM_OY + qw * ty + (qz * tx - qx * tz)
                offZ = CAM_OZ + qw * tz + (qx * ty - qy * tx)
            else
                local body = f.body
                if f.bodyOf ~= body then
                    local bh = body * RAD
                    local sb, cb = sin(bh), cos(bh)
                    f.bodyOf, f.bFwdX, f.bFwdY, f.bRightX, f.bRightY = body, -sb, cb, cb, sb
                end
                offX = f.bRightX * CAM_OX + f.bFwdX * CAM_OY
                offY = f.bRightY * CAM_OX + f.bFwdY * CAM_OY
                offZ = CAM_OZ
            end
            f.camOffX, f.camOffY, f.camOffZ = offX, offY, offZ

            local dirX, dirY, dirZ
            local cq = (g and g.cam) or (f.lens and f.lens.cam)
            if cq then
                local qx, qy, qz, qw = cq.x, cq.y, cq.z, cq.w
                dirX = 2.0 * (qx * qy - qw * qz)
                dirY = 1.0 - 2.0 * (qx * qx + qz * qz)
                dirZ = 2.0 * (qy * qz + qw * qx)
            else
                local gmb, hdg = f.gimbal, f.heading
                if f.dirGmb ~= gmb or f.dirHdg ~= hdg then
                    local pr, hr = gmb * RAD, hdg * RAD
                    local cp = cos(pr)
                    f.dirGmb, f.dirHdg = gmb, hdg
                    f.dirX, f.dirY, f.dirZ = -sin(hr) * cp, cos(hr) * cp, sin(pr)
                end
                dirX, dirY, dirZ = f.dirX, f.dirY, f.dirZ
            end
            f.camDirX, f.camDirY, f.camDirZ = dirX, dirY, dirZ

            if needProbe or hit then
                local rx, ry, rz = offX + dirX * CLEAR, offY + dirY * CLEAR, offZ + dirZ * CLEAR
                local length = sqrt(rx * rx + ry * ry + rz * rz)
                if needProbe and length > 0.001 then
                    hit, stUsed = blocked(now, drone, cx, cy, cz, cx + rx, cy + ry, cz + rz, pf, busyFrame)
                end
                if hit and length > 0.001 then
                    local sc = max(0.0, hit - CLEAR) / length
                    offX, offY, offZ = rx * sc, ry * sc, rz * sc
                    f.tucked = true
                end
            end
            f.camView = 'gimbal'
            if f.camRel ~= false or not f.camAtX or abs(f.camAtX - offX) >= 0.0005 or abs(f.camAtY - offY) >= 0.0005 or abs(f.camAtZ - offZ) >= 0.0005 then
                f.camRel, f.camAtX, f.camAtY, f.camAtZ = false, offX, offY, offZ
                attachEntity(f.cam, drone, offX + 0.0, offY + 0.0, offZ + 0.0, false)
            end
            if g and g.cam then
                if g.cam ~= f.camLastQ then
                    f.camLastQ = g.cam
                    local pitch, roll, yaw = U.euler(g.cam)
                    f.camPitch = nil
                    SetCamRot(f.cam, U.F(pitch), U.F(roll), U.F(yaw), 2)
                end
            elseif f.lens then
                f.camLastQ = nil
                easeLens(dt)
            else
                f.camLastQ = nil
                aimCam(f.gimbal, f.heading)
            end
        else
            local isAcro = f.acro ~= nil
            local heading = isAcro and f.acro.chase or f.heading
            local guard = f.camGuard
            local hit = guard and guard.hitDist or nil
            local needProbe = not guard or guard.losHandle ~= nil
                or (now >= guard.nextLos and ((hit ~= nil or now < guard.hitUntil) or not busyFrame))
            local fwdX, fwdY
            if needProbe or isAcro then
                if f.fwdOf == heading then
                    fwdX, fwdY = f.fwdX, f.fwdY
                else
                    local h = heading * RAD
                    fwdX, fwdY = -sin(h), cos(h)
                    f.fwdOf, f.fwdX, f.fwdY, f.rightX, f.rightY = heading, fwdX, fwdY, fwdY, -fwdX
                end
            end
            if needProbe then
                local fullX, fullY, fullZ = -fwdX * CHASE_DIST, -fwdY * CHASE_DIST, CHASE_HEIGHT
                hit, stUsed = blocked(now, drone, cx, cy, cz, cx + fullX * CHASE_SCALE, cy + fullY * CHASE_SCALE, cz + fullZ * CHASE_SCALE, pf, busyFrame)
            end
            local room = hit and max(0.0, hit - 0.3) / CHASE_LEN or 1.0
            if room < f.chase then
                f.chase = room
            elseif f.chase < room then
                f.chase = lerp(f.chase, room, dt * 2.0)
                if room - f.chase < 1e-4 then f.chase = room end
            end
            local ch = f.chase
            f.tucked = CHASE_LEN * ch < 0.6
            local gPitch = isAcro and -8.0 or f.gimbal
            local rel = not isAcro
            if f.camView ~= 'chase' or heading ~= f.lastChaseHdg or gPitch ~= f.lastChaseGP or ch ~= f.lastChaseCh or rel ~= f.camRel then
                f.camView = 'chase'
                if gPitch ~= f.lastChaseGP or ch ~= f.lastChaseCh or not f.chasePitch then
                    local dz = sin(gPitch * RAD) * 4.0 - CHASE_HEIGHT * ch
                    f.chasePitch = deg(atan(dz, 4.0 + CHASE_DIST * ch))
                end
                f.lastChaseHdg, f.lastChaseGP, f.lastChaseCh = heading, gPitch, ch
                if rel then
                    local ry, rz = -CHASE_DIST * ch, CHASE_HEIGHT * ch
                    if f.camRel ~= true or not f.camAtY or abs(f.camAtY - ry) >= 0.0005 or abs(f.camAtZ - rz) >= 0.0005 then
                        f.camRel, f.camAtX, f.camAtY, f.camAtZ = true, 0.0, ry, rz
                        attachEntity(f.cam, drone, 0.0, ry + 0.0, rz + 0.0, true)
                    end
                else
                    local atX, atY, atZ = -fwdX * (CHASE_DIST * ch), -fwdY * (CHASE_DIST * ch), CHASE_HEIGHT * ch
                    if f.camRel ~= false or not f.camAtX or abs(f.camAtX - atX) >= 0.0005 or abs(f.camAtY - atY) >= 0.0005 or abs(f.camAtZ - atZ) >= 0.0005 then
                        f.camRel, f.camAtX, f.camAtY, f.camAtZ = false, atX, atY, atZ
                        attachEntity(f.cam, drone, atX + 0.0, atY + 0.0, atZ + 0.0, false)
                    end
                end
                aimCam(f.chasePitch, heading)
            end
        end
        return stUsed
    end
end)()

local function blankTrace(now, pos, vel)
    return { since = now, frames = 0, maxDt = 0.0, col = 0, verr = 0.0, verrMax = 0.0, drift = 0.0, driftMax = 0.0, pos = pos, vel = vel,
        qfwd = nil, qdrift = 0.0, qcam = nil }
end

local function traceFrame(now, dt, drone)
    local t = f.trace or blankTrace(now)
    f.trace = t
    local pos, vel = GetEntityCoords(drone), GetEntityVelocity(drone)
    if t.pos and f.motors then
        local e = #(vel - t.vel)
        local d = #(pos - (t.pos + t.vel * dt))
        t.verr, t.verrMax = t.verr + e, math.max(t.verrMax, e)
        t.drift, t.driftMax = t.drift + d, math.max(t.driftMax, d)
    end
    t.frames, t.maxDt = t.frames + 1, math.max(t.maxDt, dt)
    if HasEntityCollidedWithAnything(drone) then t.col = t.col + 1 end
    if f.acro then
        local fwd = GetEntityForwardVector(drone)
        local mine = U.qrot(f.acro.q, vector3(0.0, 1.0, 0.0))
        t.qfwd = math.min(t.qfwd or 1.0, fwd.x * mine.x + fwd.y * mine.y + fwd.z * mine.z)
        t.qdrift = math.max(t.qdrift, U.qangle(U.quaternion(drone), f.acro.q))
        if f.hardCam then
            local rot = GetFinalRenderedCamRot(2)
            local seen = U.rotationToDirection(rot.x, rot.z)
            local look = f.acro.look
            t.qcam = math.min(t.qcam or 1.0, seen.x * look.x + seen.y * look.y + seen.z * look.z)
        end
    end
    if now - t.since < 1000 then return end
    local n = math.max(t.frames, 1)
    local acro = f.acro and ('acro thr=%.1fg qfwd=%.3f qdrift=%.1f qcam=%s'):format(f.acro.thrust / GRAVITY, t.qfwd or 1.0, t.qdrift,
        t.qcam and ('%.3f'):format(t.qcam) or '-') or (f.glide and ('acro=glide lean=%.0f/%.0f bank=%.0f look=%.0f turn=%.0f spin=%.0f thr=%.1fg gimbal=%.0f'):format(
        f.glide.pitch, f.glide.roll, f.glide.bank, lookPitch(f.glide), U.qangle(f.glide.turn, IDENTITY), #f.glide.spin, f.glide.thrust / GRAVITY, f.gimbal)) or 'acro=off'
    local a = f.adopt or blankAdopt()
    f.adopt = nil
    print(('[%s] trace fps=%d maxdt=%dms col=%d verr=%.2f/%.2f drift=%.3f/%.3f ctrl=%s owner=%s motors=%s spd=%.1f view=%s adopt hit=%d/%+.1f engine=%d/%+.1f rejected=%d/%+.1f top=%.1f %s'):format(
        RESOURCE, t.frames, math.floor(t.maxDt * 1000), t.col, t.verr / n, t.verrMax, t.drift / n, t.driftMax,
        tostring(NetworkHasControlOfEntity(drone)), tostring(NetworkGetEntityOwner(drone) == PlayerId()), tostring(f.motors), #f.vel, f.view,
        a.hit, a.hitGain, a.engine, a.engineGain, a.rejected, a.rejectedGain, a.top, acro))
    f.trace = blankTrace(now, t.pos, t.vel)
end

local function loop()
    local ff = f
    local frame = ff.frame or 0
    local keys = C.controls.keyboard
    local pad = C.controls.pad
    local getTimer, getDt, getCoords = GetGameTimer, GetFrameTime, GetEntityCoords
    local doesExist = DoesEntityExist
    local isKb = IsUsingKeyboard
    local disableAll = DisableAllControlActions
    local enableCtrl = EnableControlAction
    local disableCtrl = DisableControlAction
    local hideHud = HideHudAndRadarThisFrame
    local justPressed = IsDisabledControlJustPressed
    local ioRead, ioButtons, ioSync = IO.read, IO.buttons, IO.sync
    local cLeave = ff.ids.leave
    while DC.piloting do
        local now = getTimer()
        local dt = getDt()
        if dt < 0.001 then dt = 0.001 elseif dt > 0.1 then dt = 0.1 end
        local s = DC.session
        local drone = s and s.entity
        if not drone or not doesExist(drone) then P.stop('gone'); break end
        local conf = s.conf
        local pos = getCoords(drone)
        frame = frame + 1
        ff.pos, ff.posAt, ff.frame = pos, now, frame
        local pf = PF.enabled
        if pf then PF.on('cxdrone:frame'); PF.on('cxdrone:controls') end
        if frame % 10 == 1 then
            local kb = isKb(2)
            if kb ~= ff.kb then
                ff.kb = kb
                local ids = kb and keys or pad
                ff.ids = ids
                cLeave = ids.leave
                ioSync(ids, nil)
                ff.legendSig, ff.legendKey = nil, nil
            end
        end

        local selfFilm = ff.cine ~= nil and ff.cine.self
        if selfFilm or ff.pendingLeave then
            disableCtrl(0, keys.acro, true)
            disableCtrl(0, pad.acro, true)
            disableCtrl(0, keys.leave, true)
            disableCtrl(0, pad.leave, true)
            local ped = PlayerPedId()
            SetEntityNoCollisionEntity(drone, ped, true)
            local vehicle = GetVehiclePedIsIn(ped, false)
            if vehicle ~= 0 then SetEntityNoCollisionEntity(drone, vehicle, true) end
        else
            disableAll(0)
            enableCtrl(0, 199, true)
            enableCtrl(0, 200, true)
            enableCtrl(0, 245, true)
            enableCtrl(0, 249, true)
        end
        hideHud()
        if pf then PF.off() end

        local left = false
        local didSlow = false
        local stUsed = false
        local wantSlow = not ff.ending and now >= ff.nextSlow
        local wantHudPre = not wantSlow and now >= ff.nextHud
        local busyFrame = wantSlow or wantHudPre
        if not ff.ending then
            if C.debug then traceFrame(now, dt, drone) end
            if ff.raceHold then
                FreezeEntityPosition(drone, true)
            else
                if pf then PF.on('cxdrone:input') end
                local input = selfFilm and IDLE or ioRead(now, dt)
                ioButtons(now, dt, drone, conf)
                if pf then PF.off() end
                if not ff.ending then
                    if ff.acquiring then
                        if pf then PF.on('cxdrone:acquire') end
                        stepAcquire(now, drone)
                        if pf then PF.off() end
                    end
                    if pf then PF.on('cxdrone:fly') end
                    stUsed = fly(now, dt, drone, conf, input, pos, pf, busyFrame)
                    if pf then PF.off() end
                end
            end
            if C.debug and ff.trace then
                if ff.velDirty then ff.vel = vector3(ff.vx, ff.vy, ff.vz); ff.velDirty = false end
                ff.trace.pos, ff.trace.vel = getCoords(drone), ff.vel
            end
            if DC.piloting and not ff.ending and wantSlow then
                ff.nextSlow = now + 350
                didSlow = true
                if pf then PF.on('cxdrone:slow') end
                if ff.slowPhase == 0 then
                    ff.slowPhase = 1
                    slowDrone(now, drone, conf, pos)
                else
                    ff.slowPhase = 0
                    slowPed(now)
                end
                if pf then PF.off() end
            end
            left = (justPressed(0, cLeave) or ff.pendingLeave) and DC.piloting and not ff.ending and not ff.falling
        end
        if left or not DC.piloting then
            if pf then PF.off() end
            if left then P.stop('leave') end
            break
        end

        if not ff.rotAt or frame % 4 == 0 then
            if pf then PF.on('cxdrone:rotors') end
            spinRotors(now, drone)
            if pf then PF.off() end
        end
        if pf then PF.on('cxdrone:camera') end
        local wantHud = not didSlow and now >= ff.nextHud
        local camBusy = didSlow or wantHud or stUsed
        local camSt = camera(now, dt, drone, pos, pf, camBusy)
        if ff.tucked then SetEntityLocallyInvisible(drone) end
        if pf then PF.off() end
        if not ff.ending then
            local rngSt = false
            if ff.view == 'gimbal' then
                local rp = ff.rangeProbe
                if rp.handle or (not (camBusy or camSt) and now >= (rp.next or 0)) then
                    if pf then PF.on('cxdrone:rangefind') end
                    rngSt = rangefind(now, drone, pos, camBusy or camSt)
                    if pf then PF.off() end
                end
            elseif ff.range then
                ff.range, ff.rangePoint = nil, nil
            end
            local cvx, cvy
            if ff.velDirty then
                cvx, cvy = ff.vx, ff.vy
            else
                local v = ff.vel
                cvx, cvy = v.x, v.y
            end
            if cvx ~= 0.0 or cvy ~= 0.0 then
                local cp = ff.clearProbe
                if cp.handle or (not (camBusy or camSt or rngSt) and now >= (cp.next or 0)) then
                    if pf then PF.on('cxdrone:clearance') end
                    clearance(now, drone, camBusy or camSt or rngSt)
                    if pf then PF.off() end
                end
            elseif ff.clearance then
                ff.clearance = nil
            end
        end
        if ff.light and ff.motors then
            if pf then PF.on('cxdrone:spotlight') end
            drawSpotlight(drone)
            if pf then PF.off() end
        end
        if ff.lock and not ff.lock.hiddenSince and (ff.lock.point or doesExist(ff.lock.entity))
            and (not ff.cine or (not ff.lock.self and now - ff.lock.since < 1200)) then
            if pf then PF.on('cxdrone:bracket') end
            drawBracket(ff.lock)
            if pf then PF.off() end
        end
        if now >= ff.nextPresent then present(now, false) end

        if wantHud then
            ff.nextHud = now + 333
            if ff.status == 'starting' and not ff.takeoff then ff.status = 'flying' end
            if s.state ~= 'crashed' then s.state = (ff.motors or ff.falling) and 'flying' or 'landed' end
            if pf then PF.on('cxdrone:hud.build') end
            local state = hudState(now, conf, drone, pos)
            if pf then PF.off(); PF.on('cxdrone:hud.send') end
            H.state(state)
            if pf then PF.off(); PF.on('cxdrone:legend') end
            if s.carrier or ff.dockOffer then P.dock.update(pos) end
            updateLegend(now)
            H.legend(ff.legendSig and legendPx or 0)
            if pf then PF.off() end
        end
        if pf then PF.off() end
        Wait(0)
    end
end

local function launch(drone, ped)
    local at = GetEntityCoords(ped)
    local heading = GetEntityHeading(ped)
    local found, ground = GetGroundZFor_3dCoord(at.x, at.y, at.z + 0.5, false)
    local height = (found and ground or at.z - 1.0) + C.flight.launchHeight
    local chest = GetPedBoneCoords(ped, 24818, 0.0, 0.0, 0.0)
    local fwd, right = forward(heading)
    local spot, facing, best = nil, heading, -1.0
    for _, dir in ipairs({ fwd, right, -right, -fwd }) do
        local want = vector3(at.x, at.y, height) + dir * 1.2
        local handle = StartExpensiveSynchronousShapeTestLosProbe(chest.x, chest.y, chest.z, want.x, want.y, want.z, SOLID, drone, 7)
        local _, hit, coords = GetShapeTestResult(handle)
        local clear = not (hit == 1 or hit == true)
        local room = clear and 1.2 or #(coords - chest) - 0.45
        if room > best then
            best = room
            local toward = (want - chest) / #(want - chest)
            local near = chest + toward * D.clamp(room, 0.35, 1.2)
            spot, facing = vector3(near.x, near.y, height), U.heading(dir.x, dir.y)
        end
        if clear then break end
    end
    SetEntityNoCollisionEntity(drone, ped, true)
    SetEntityCoordsNoOffset(drone, spot.x, spot.y, spot.z, false, false, false)
    SetEntityRotation(drone, 0.0, 0.0, U.F(facing), 2, true)
    SetEntityVelocity(drone, 0.0, 0.0, 0.0)
    motorsOn(drone, true)
    f.spin = C.rotors.hover
    SetHeliBladesSpeed(drone, U.F(f.spin))
    return facing
end

local ignoreCamCollision = SetGameplayCamIgnoreEntityCollisionThisUpdate
    or function(entity) return Citizen.InvokeNative(0x2AED6301F67007D5, entity) end

local function canToss(ped)
    return IsPedOnFoot(ped) and not IsEntityDead(ped) and not IsPedRagdoll(ped) and not IsPedFalling(ped)
        and not IsPedSwimming(ped) and not IsPedClimbing(ped) and not IsPedInCover(ped, false)
end

local function holdStill()
    DisableAllControlActions(0)
    for _, control in ipairs({ 1, 2, 199, 200, 245, 249 }) do EnableControlAction(0, control, true) end
end

local function handPoint(ped, heading)
    local hold = C.launch.hold
    local hand = GetPedBoneCoords(ped, hold.bone, 0.0, 0.0, 0.0)
    return hand + forward(heading) * hold.forward + UP * hold.up
end

local function preloadPilot()
    U.loadAnim(C.pilot.anim.dict, 1000)
    if C.pilot.prop then
        local hash = U.loadModel(C.pilot.prop.model, 2000)
        if hash then SetModelAsNoLongerNeeded(hash) end
    end
end

local tossing = false

local function toss(s, drone, ped)
    local conf = C.launch
    local anim = conf.anim
    if not conf.enabled or not canToss(ped) then return nil end
    if not HasAnimDictLoaded(anim.dict) and not U.loadAnim(anim.dict, 1500) then return nil end
    preloadPilot()
    local heading = GetEntityHeading(ped)
    SetCurrentPedWeapon(ped, UNARMED, true)
    ClearPedTasks(ped)
    SetEntityNoCollisionEntity(drone, ped, true)
    FreezeEntityPosition(drone, true)
    SetEntityVisible(drone, false, false)
    TaskPlayAnim(ped, anim.dict, anim.name, 4.0, -2.0, -1, anim.flag, 0.0, false, false, false)
    local startBy = U.now() + 1000
    local last, lastAt, velocity, released = nil, 0, vector3(0.0, 0.0, 0.0), false
    while not released do
        Wait(0)
        holdStill()
        if DC.stopped or DC.session ~= s or not DoesEntityExist(drone) or not canToss(ped) then break end
        SetEntityNoCollisionEntity(drone, ped, true)
        ignoreCamCollision(drone)
        if IsEntityPlayingAnim(ped, anim.dict, anim.name, 3) then
            local phase = GetEntityAnimCurrentTime(ped, anim.dict, anim.name)
            if phase >= conf.grab then
                local now = U.now()
                heading = GetEntityHeading(ped)
                local point = handPoint(ped, heading)
                if last and now > lastAt then
                    local dt = (now - lastAt) / 1000.0
                    velocity = velocity + ((point - last) / dt - velocity) * (1.0 - math.exp(-dt / 0.03))
                end
                last, lastAt = point, now
                SetEntityCoordsNoOffset(drone, point.x, point.y, point.z, false, false, false)
                SetEntityRotation(drone, 0.0, 0.0, U.F(heading), 2, true)
                if not IsEntityVisible(drone) then SetEntityVisible(drone, true, false) end
                released = phase >= conf.release
            end
        elseif U.now() > startBy then
            break
        end
    end
    if not released then StopAnimTask(ped, anim.dict, anim.name, 2.0) end
    RemoveAnimDict(anim.dict)
    if not DoesEntityExist(drone) then return nil end
    SetEntityVisible(drone, true, false)
    if not released then return nil end
    local fwd = forward(heading)
    local outward = velocity.x * fwd.x + velocity.y * fwd.y
    if outward < conf.push then velocity = velocity + fwd * (conf.push - outward) end
    velocity = vector3(velocity.x, velocity.y, math.max(velocity.z, conf.lift))
    local speed = #velocity
    if speed > conf.maxSpeed then velocity = velocity * (conf.maxSpeed / speed) end
    motorsOn(drone, true)
    f.spin = 0.0
    SetHeliBladesSpeed(drone, 0.0)
    SetEntityVelocity(drone, U.F(velocity.x), U.F(velocity.y), U.F(velocity.z))
    f.vel = velocity
    return heading
end

local LIMBS = { { 45509, 61163 }, { 61163, 18905 }, { 18905, 60309 }, { 40269, 28252 }, { 28252, 57005 }, { 57005, 28422 }, { 31086, 24818 } }

local function apart(p, a, b)
    local ab, ap = b - a, p - a
    local span = ab.x * ab.x + ab.y * ab.y + ab.z * ab.z
    local t = span > 0.0001 and D.clamp((ap.x * ab.x + ap.y * ab.y + ap.z * ab.z) / span, 0.0, 1.0) or 0.0
    return #(p - (a + ab * t))
end

local function clearOf(drone, ped)
    local low, high = GetModelDimensions(GetEntityModel(drone))
    local reach = math.sqrt(math.max(-low.x, high.x) ^ 2 + math.max(-low.y, high.y) ^ 2) + C.launch.clearance
    local at = GetEntityCoords(drone)
    for _, limb in ipairs(LIMBS) do
        if apart(at, GetPedBoneCoords(ped, limb[1], 0.0, 0.0, 0.0), GetPedBoneCoords(ped, limb[2], 0.0, 0.0, 0.0)) < reach then return false end
    end
    return true
end

local function watchToss(s, drone, ped, conf)
    local started = U.now()
    local watch, limit = math.floor(C.launch.watch * 1000), math.floor(C.launch.watch * 1000) + 1500
    local clear, spun = false, false
    while not DC.stopped and DC.session == s and DoesEntityExist(drone) and f.motors do
        local elapsed = U.now() - started
        if elapsed >= limit or (clear and elapsed >= watch) then break end
        Wait(0)
        holdStill()
        SetEntityNoCollisionEntity(drone, ped, true)
        ignoreCamCollision(drone)
        local dt = D.clamp(GetFrameTime(), 0.001, 0.1)
        clear = clearOf(drone, ped)
        if clear then
            if not spun then spun, f.spin = true, C.rotors.hover end
            local now = U.now()
            fly(now, dt, drone, conf, IDLE, GetEntityCoords(drone))
            spinRotors(now, drone)
        else
            f.vel = f.vel * math.exp(-dt * 1.5)
            SetHeliBladesSpeed(drone, 0.0)
            SetEntityVelocity(drone, U.F(f.vel.x), U.F(f.vel.y), U.F(f.vel.z))
        end
    end
    if not clear and not DC.stopped and DC.session == s and DoesEntityExist(drone) and f.motors then
        motorsOn(drone, false)
        f.vel = GetEntityVelocity(drone)
        f.falling = { since = U.now(), still = 0.0 }
    end
end

local function leaving(s, hold)
    TriggerServerEvent(RESOURCE .. ':leave', { state = s.state, hold = hold, light = f.light, tilt = math.floor(f.lightPitch + 0.5) })
end

local function hover(s, drone)
    f.vel = vector3(0.0, 0.0, 0.0)
    SetEntityVelocity(drone, 0.0, 0.0, 0.0)
    SetEntityRotation(drone, 0.0, 0.0, U.F(f.body), 2, true)
    FreezeEntityPosition(drone, true)
    s.state = 'unattended'
    leaving(s, true)
end

local function undock(s, drone, action)
    f.detached = nil
    releaseLock()
    if not f.motors then
        if f.falling and s.state ~= 'crashed' then
            s.state = 'unattended'
            leaving(s, false)
            Autopilot.fall(drone)
        else
            leaving(s, false)
        end
        return
    end
    if action == 'hover' then hover(s, drone) else Autopilot.unattended(action, f.body) end
end

local function away(now, s, drone, conf)
    local event = link(now, drone, conf)
    if f.ending or not f.detached then return end
    if event == 'control' then undock(s, drone, 'hover')
    elseif event == 'lost' then U.notify('notify.trackingLost', 'info'); undock(s, drone, C.signal.onLost)
    elseif event == 'battery' then undock(s, drone, 'return')
    elseif downed(PlayerPedId()) then undock(s, drone, 'hover') end
end

local function track(s, drone)
    Autopilot.cancel()
    local gen = Autopilot.gen
    f.detached, f.boost, f.tracked = gen, false, drone
    CreateThread(function()
        while f.detached == gen and Autopilot.gen == gen and DC.session == s and not DC.piloting and not DC.stopped
            and not f.ending and DoesEntityExist(drone) do
            local now = U.now()
            fly(now, D.clamp(GetFrameTime(), 0.001, 0.1), drone, s.conf, IDLE, GetEntityCoords(drone))
            if f.detached ~= gen or f.ending then break end
            if not f.lock or not f.motors then undock(s, drone, C.flight.leave); break end
            if now >= f.nextSlow then
                f.nextSlow = now + 250
                away(now, s, drone, s.conf)
            end
            present(now, false)
            Wait(0)
        end
        if f.detached == gen then f.detached, f.lock = nil, nil end
    end)
end

function P.start()
    local s = DC.session
    if DC.piloting or tossing or not s or not DoesEntityExist(s.entity) then return false end
    local drone = s.entity
    local kept = f.detached and f.tracked == drone and f.lock and not f.ending and {
        lock = f.lock, vel = f.vel, heading = f.heading, body = f.body, gimbal = f.gimbal, lightPitch = f.lightPitch, pitch = f.pitch,
        roll = f.roll, mode = f.mode, zoom = f.zoom, vision = f.vision, rth = f.rth, landing = f.landing, lowReturned = f.lowReturned,
        warned = f.warned, agl = f.agl, groundProbe = f.groundProbe, distance = f.distance,
    } or nil
    f.detached = nil
    local resumed = not kept and s.state == 'unattended' and Autopilot.active() or nil
    if not U.control(drone, 2000) then
        if kept then track(s, drone) end
        U.notify('notify.control')
        return false
    end
    SetNetworkIdCanMigrate(s.netId, false)
    Autopilot.cancel()
    s.descending = false
    reset()
    local conf = s.conf
    f.heading = GetEntityHeading(drone)
    f.agl = math.max(0.0, GetEntityHeightAboveGround(drone))
    f.body = f.heading
    f.view = DC.prefs.view == 'chase' and 'chase' or 'gimbal'
    f.light = s.light == true
    if s.launch and s.carrier then P.col.set(drone, false) end
    FreezeEntityPosition(drone, false)
    SetEntityDynamic(drone, true)
    U.hardenDrone(drone)
    if s.fresh then
        s.fresh = false
        SetVehicleFixed(drone)
        SetVehicleBodyHealth(drone, U.F(conf.health))
        SetVehicleEngineHealth(drone, 1000.0)
        SetVehiclePetrolTankHealth(drone, 1000.0)
    end
    U.foldEngineDamage(drone)
    SetVehicleDoorsLocked(drone, 2)
    local ped = PlayerPedId()
    local tossed = nil
    local seated = P.inCarrier(ped)
    if s.launch then
        s.launch = false
        local padLaunched = false
        if s.carrier and DroneCarrier then
            local cveh = DroneCarrier.entityFromNet(s.carrier)
            local ccfg = cveh ~= 0 and DroneCarrier.configFor(cveh) or nil
            if cveh ~= 0 and ccfg then
                local padPos, padHeading = DroneCarrier.padWorld(cveh, ccfg, Autopilot.rest(drone))
                if padPos then
                    local lidWait = DroneDock.launch(cveh, ccfg)
                    DroneDock.ghost(cveh, drone)
                    SetEntityNoCollisionEntity(drone, cveh, true)
                    SetEntityNoCollisionEntity(drone, ped, true)
                    SetEntityCoordsNoOffset(drone, padPos.x, padPos.y, U.F(padPos.z + 0.05), false, false, false)
                    SetEntityRotation(drone, 0.0, 0.0, U.F(padHeading), 2, true)
                    SetEntityVelocity(drone, 0.0, 0.0, 0.0)
                    motorsOn(drone, true)
                    f.spin = lidWait > 0 and 0.0 or C.rotors.hover
                    SetHeliBladesSpeed(drone, U.F(f.spin))
                    f.heading = padHeading
                    f.body = padHeading
                    f.takeoff = {
                        at = U.now() + lidWait,
                        veh = cveh,
                        targetZ = padPos.z + DroneDock.rise(ccfg, cveh) + C.flight.takeoffHeight,
                        ride = lidWait > 0 and DroneDock.rides(ccfg) and { veh = cveh, cfg = ccfg, rest = Autopilot.rest(drone) } or nil,
                    }
                    f.status = 'starting'
                    s.state = 'flying'
                    padLaunched = true
                end
            end
        end
        if not padLaunched then
            P.col.set(drone, true)
            tossing = true
            local ok, heading = pcall(toss, s, drone, ped)
            tossed = ok and heading or nil
            if not ok then
                print(('[%s] launch toss failed: %s'):format(RESOURCE, heading))
                if DoesEntityExist(drone) then SetEntityVisible(drone, true, false) end
            end
            if DC.session ~= s or not DoesEntityExist(drone) then tossing = false; return false end
            f.heading = tossed or launch(drone, ped)
            f.body = f.heading
            s.state = 'flying'
            if tossed then
                local watched, failure = pcall(watchToss, s, drone, ped, conf)
                if not watched then print(('[%s] launch watch failed: %s'):format(RESOURCE, failure)) end
            end
            tossing = false
            if DC.session ~= s or not DoesEntityExist(drone) then return false end
        end
    elseif s.state == 'flying' or s.state == 'unattended' then
        motorsOn(drone, true)
        s.state = 'flying'
    else
        motorsOn(drone, false)
        if s.state ~= 'crashed' then park(drone) end
        f.status = 'landed'
    end
    f.health = GetVehicleBodyHealth(drone) + GetVehicleEngineHealth(drone)
    f.lightPitch = D.clamp(f.gimbal, C.spotlight.traverse.min, C.spotlight.traverse.max)
    if kept then
        for key, value in pairs(kept) do f[key] = value end
        f.spin = C.rotors.hover
    elseif resumed == 'return' and f.motors then
        f.rth = { forced = false, reason = 'pilot' }
    elseif resumed == 'land' and f.motors then
        f.landing = true
    end
    if not kept and not s.race then applyStartMode(conf) end

    f.pedHealth = vitals(ped)
    if not seated then
        SetCurrentPedWeapon(ped, UNARMED, true)
        SetPedCanSwitchWeapon(ped, false)
        if not tossed then ClearPedTasks(ped) end
        playPilotAnim(ped)
        attachTablet(ped)
    end

    f.cam = CreateCam('DEFAULT_SCRIPTED_CAMERA', true)
    SetCamFov(f.cam, U.F(f.fov))
    SetCamNearClip(f.cam, 0.05)
    applyView(drone)
    local startNow = GetGameTimer()
    f.home = Autopilot.home()
    f.ids = f.kb and C.controls.keyboard or C.controls.pad
    IO.sync(f.ids, conf)
    f.groundProbe.flags = s.race and 1 or nil
    f.batAt = startNow
    f.drainAt = startNow
    f.nextSlow = startNow + 50
    f.nextHud = startNow
    camera(startNow, 0.016, drone, GetEntityCoords(drone))
    RenderScriptCams(true, true, 450, true, true)
    SetFocusEntity(drone)
    applyVision()

    U.hud(false)
    DC.piloting = true
    TriggerEvent('cortex-drone:piloting', true)
    if DroneCarrier then DroneCarrier.onPilotStart() end
    f.legendUntil = U.now() + 20000
    local text = Locale.prefixed('ui.')
    for key, value in pairs(Locale.prefixed('warning.')) do text[key] = value end
    H.open({
        text = text, units = DC.prefs.units, safezone = GetSafeZoneSize(),
        type = { label = conf.label, zoomMax = conf.zoomMax, features = conf.features, payload = (conf.payload and not s.race) and conf.payload.kind or false,
            light = conf.features.spotlight and { min = C.spotlight.traverse.min, max = C.spotlight.traverse.max } or false,
            range = s.race and 0 or conf.range, fade = C.signal.fadeStart },
    })
    TriggerServerEvent(RESOURCE .. ':pilot', { on = true, flying = f.motors })
    present(U.now(), true)
    U.sound('start')
    CreateThread(loop)
    return true
end

function P.devState()
    local s = DC.session
    local drone = s and s.entity
    local g = f.glide
    if f.velDirty then f.vel = vector3(f.vx, f.vy, f.vz); f.velDirty = false end
    local live = drone and DoesEntityExist(drone)
    local rot = live and GetEntityRotation(drone, 2)
    local spin = live and GetEntityRotationVelocity(drone)
    local cam = f.cam and GetFinalRenderedCamRot(2)
    return {
        piloting = DC.piloting == true, state = s and s.state or false, kind = s and s.kind or false, motors = f.motors == true,
        takeoff = f.takeoff ~= nil, collision = live and (not GetEntityCollisionDisabled(drone)) or false,
        dock = (f.dockOffer and 'offer') or (f.rth and f.rth.veh and 'landing') or false, keyboard = f.kb == true,
        acro = (f.acro and 'manual') or (g and 'glide') or false, controls = DC.prefs.acroControls, mode = f.mode, view = f.view,
        gimbal = f.gimbal, heading = f.heading, agl = f.agl, speed = #f.vel, recover = f.recover ~= nil,
        lean = g and { g.pitch, g.roll, g.bank } or false, look = g and lookPitch(g) or 0.0, aim = g and glideAim(g) or false, nose = g and g.nose or false,
        lens = (g and { g.lensPitch, g.lensRoll }) or (f.lens and { f.lens.pitch, f.lens.roll }) or false, turnRate = g and math.deg(g.rate) or 0.0, spin = g and #g.spin or 0.0,
        turn = g and U.qangle(g.turn, IDENTITY) or 0.0, thrust = g and g.thrust / GRAVITY or false,
        rotation = rot and { rot.x, rot.y, rot.z } or false, spin = spin and { spin.x, spin.y, spin.z } or false,
        camera = cam and { cam.x, cam.y, cam.z } or false, adopt = f.adoptTotal or false,
    }
end

function P.devAcro()
    local s = DC.session
    if not DC.piloting or not s or not DoesEntityExist(s.entity) then return P.devState() end
    toggleAcro(s.entity, kind())
    return P.devState()
end

function P.devGlide(input)
    local g = f.glide
    if g then
        g.dev = { x = input.x or 0.0, y = input.y or 0.0, fx = input.fx or 0.0, fy = input.fy or 0.0, yaw = input.yaw or 0.0,
            look = input.look or 0.0, ends = U.now() + (input.time or 1.0) * 1000.0 }
    end
    return P.devState()
end

function P.devPose(x, y, z, heading, gimbal)
    local s = DC.session
    if not DC.piloting or not s or not DoesEntityExist(s.entity) then return P.devState() end
    local drone = s.entity
    SetEntityCoordsNoOffset(drone, U.F(x), U.F(y), U.F(z), false, false, false)
    SetEntityRotation(drone, 0.0, 0.0, U.F(heading), 2, true)
    SetEntityVelocity(drone, 0.0, 0.0, 0.0)
    f.vel, f.vx, f.vy, f.vz, f.velDirty = vector3(0.0, 0.0, 0.0), 0.0, 0.0, 0.0, false
    f.heading, f.body, f.pitch, f.roll = U.F(heading), U.F(heading), 0.0, 0.0
    if gimbal then f.gimbal = U.F(gimbal) end
    return P.devState()
end

function P.stop(reason)
    if not DC.piloting or (reason == 'leave' and f.falling) then return end
    DC.piloting = false
    TriggerEvent('cortex-drone:piloting', false)
    if DroneCarrier then pcall(DroneCarrier.onPilotStop) end
    local s = DC.session
    local drone = s and s.entity
    pcall(H.close)
    pcall(P.dock.hide)
    pcall(hideLegend)
    pcall(U.hud, true)
    if f.cam then
        pcall(RenderScriptCams, false, reason ~= 'stopped', 350, true, true)
        pcall(DestroyCam, f.cam, false)
        f.cam = nil
    end
    pcall(ClearFocus)
    pcall(SetNightvision, false)
    pcall(SetSeethrough, false)
    pcall(ClearTimecycleModifier)
    f.fuzz = 0.0
    local ped = PlayerPedId()
    pcall(removeTablet)
    pcall(StopAnimTask, ped, C.pilot.anim.dict, C.pilot.anim.name, 2.0)
    pcall(SetPedCanSwitchWeapon, ped, true)
    pcall(RemoveAnimDict, C.pilot.anim.dict)
    f.acquiring = nil
    local c = f.cine
    f.cine, f.pendingLeave = nil, false
    if c then
        if f.lock and f.lock.self then f.lock = nil end
        if s and drone and DoesEntityExist(drone) then keepFollow(c, drone) end
        if c.speed and f.mode == c.speed then f.mode = c.mode end
    end
    if f.velDirty then f.vel = vector3(f.vx, f.vy, f.vz); f.velDirty = false end
    if f.acro then f.gimbal = f.acro.gimbal end
    if f.motors and (f.acro or f.recover or f.glide) and drone and DoesEntityExist(drone) then
        pcall(SetEntityAngularVelocity, drone, 0.0, 0.0, 0.0)
        pcall(SetEntityRotation, drone, 0.0, 0.0, U.F(f.body), 2, true)
    end
    f.acro, f.recover, f.glide, f.hardCam = nil, nil, nil, false
    if s then s.light = f.light end
    local tracking = f.lock and f.motors and not f.ending and DETACH[reason] and f.agl >= 0.4 and s and s.state ~= 'crashed'
        and drone and DoesEntityExist(drone) and not downed(ped)
    if not tracking then f.lock = nil end

    if reason == 'stopped' or not s or not drone or not DoesEntityExist(drone) then
        if drone and DoesEntityExist(drone) then P.col.set(drone, true) end
        return
    end
    if tracking then
        P.col.set(drone, true)
        s.state = 'unattended'
        leaving(s, false)
        track(s, drone)
        return
    end
    if f.falling and s.state ~= 'crashed' then
        P.col.set(drone, true)
        s.state = 'unattended'
        leaving(s, false)
        Autopilot.fall(drone)
        return
    end
    if s.state ~= 'crashed' and f.motors then
        local action = C.flight.leave
        if reason == 'lost' then action = 'hover'
        elseif reason ~= 'control' and f.rth then action = 'return'
        elseif reason ~= 'control' and f.landing then action = 'land' end
        if f.agl < 0.4 then
            land(drone)
        elseif action == 'hover' then
            P.col.set(drone, true)
            hover(s, drone)
            return
        else
            s.state = 'unattended'
            Autopilot.unattended(action, f.body)
        end
    else
        P.col.set(drone, true)
    end
    leaving(s, false)
end

function P.motors() return f.motors end
function P.launching() return tossing end
function P.tracking() return f.detached ~= nil end
function P.locked() return f.lock ~= nil end
function P.beam() if f.detached then return f.lightPitch, f.body end end

function P.raceHold(on)
    local s = DC.session
    if not on then
        if f.raceHold and s and DoesEntityExist(s.entity) and f.motors then FreezeEntityPosition(s.entity, false) end
        f.raceHold = nil
        return true
    end
    if not s or not s.race or not DC.piloting then return false end
    f.raceHold = true
    return true
end

function P.raceRespawn(x, y, z, h)
    local s = DC.session
    if not s or not s.race or not DC.piloting or not DoesEntityExist(s.entity) then return false end
    local drone = s.entity
    if not NetworkHasControlOfEntity(drone) then NetworkRequestControlOfEntity(drone) end
    f.acro, f.glide, f.recover, f.takeoff, f.landing, f.rth = nil, nil, nil, nil, false, nil
    f.falling, f.lock, f.lens, f.landTimer, f.boost, f.braking, f.lostSince, f.lostActed = nil, nil, nil, 0.0, false, false, nil, false
    SetVehicleFixed(drone)
    SetVehicleDeformationFixed(drone)
    SetEntityHealth(drone, 1000)
    SetHeliMainRotorHealth(drone, 1000.0)
    SetHeliTailRotorHealth(drone, 1000.0)
    SetVehicleUndriveable(drone, false)
    U.hardenDrone(drone)
    SetEntityCoordsNoOffset(drone, U.F(x), U.F(y), U.F(z), false, false, false)
    SetEntityRotation(drone, 0.0, 0.0, U.F(h), 2, true)
    SetEntityVelocity(drone, 0.0, 0.0, 0.0)
    SetEntityAngularVelocity(drone, 0.0, 0.0, 0.0)
    SetVehicleBodyHealth(drone, U.F(s.conf.health))
    SetVehicleEngineHealth(drone, 1000.0)
    SetVehiclePetrolTankHealth(drone, 1000.0)
    f.vel, f.vx, f.vy, f.vz, f.velDirty = vector3(0.0, 0.0, 0.0), 0.0, 0.0, 0.0, false
    f.heading, f.body, f.pitch, f.roll = U.F(h), U.F(h), 0.0, 0.0
    f.health = GetVehicleBodyHealth(drone) + GetVehicleEngineHealth(drone)
    f.ending, f.status = nil, 'flying'
    s.state = 'flying'
    motorsOn(drone, true)
    holdRaceAcro(drone)
    present(U.now(), true)
    CreateThread(function() U.call('respawn', {}) end)
    return true
end

function P.raceGo()
    local s = DC.session
    f.raceHold = nil
    if not s or not s.race or not DC.piloting or not DoesEntityExist(s.entity) or f.ending then return false end
    local drone = s.entity
    f.takeoff, f.landing, f.rth, f.falling, f.landTimer = nil, false, nil, nil, 0.0
    if not f.motors then
        motorsOn(drone, true)
        TriggerServerEvent(RESOURCE .. ':pilot', { on = true, flying = true })
        U.sound('start')
    end
    FreezeEntityPosition(drone, false)
    s.state, f.status = 'flying', 'flying'
    holdRaceAcro(drone)
    present(U.now(), true)
    return true
end
