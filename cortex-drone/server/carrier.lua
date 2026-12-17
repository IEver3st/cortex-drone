local C, D, B = Config, DroneDomain, Bridge
local RESOURCE = GetCurrentResourceName()

DroneCarrierServer = {}
local CS = DroneCarrierServer

local byHash = {}
for name, cfg in pairs(C.carriers or {}) do
    if type(cfg) == 'table' then
        local hash = type(name) == 'number' and name or joaat(tostring(name))
        cfg.hash = hash
        cfg.modelName = tostring(name)
        byHash[hash] = cfg
    end
end

-- Per-carrier runtime state keyed by vehicle network ID:
-- { netId, cfg, battery, updatedAt, pilot, pilotName, airborne, piloting, droneNet, kind, state, viewers = { [src]=true } }
local carriers = {}
local viewerCarrier = {}

local function now() return GetGameTimer() end

local function entityOf(netId)
    if math.type(netId) ~= 'integer' or netId <= 0 then return 0 end
    local veh = NetworkGetEntityFromNetworkId(netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) or GetEntityType(veh) ~= 2 then return 0 end
    return veh
end

function CS.configForModel(hash)
    return byHash[hash]
end

function CS.resolve(src, netId)
    local veh = entityOf(netId)
    if veh == 0 then return nil end
    if src and GetEntityRoutingBucket(veh) ~= GetPlayerRoutingBucket(src) then return nil end
    local cfg = byHash[GetEntityModel(veh)]
    if not cfg then return nil end
    return veh, cfg
end

local LOSS_REASONS = {
    destroyed = true,
    abandoned = true,
    seized = true,
    gone = true,
    timeout = true,
    too_far = true,
}

local function remainingSeconds(untilAt)
    if not untilAt then return 0 end
    local diff = untilAt - now()
    if diff <= 0 then return 0 end
    return math.ceil(diff / 1000.0)
end

local function refreshSolar(rec)
    local t = now()
    local changed = false
    if rec.lost and rec.respawnAt and t >= rec.respawnAt then
        rec.lost = false
        rec.respawnAt = nil
        rec.battery = 100.0
        rec.state = 'docked'
        changed = true
    end
    if rec.cooldownUntil and t >= rec.cooldownUntil then
        rec.cooldownUntil = nil
        changed = true
    end
    if not rec.airborne and not rec.lost and rec.cfg.solarChargePerMinute and rec.cfg.solarChargePerMinute > 0 and rec.battery < 100.0 then
        local mins = math.max(0.0, (t - rec.updatedAt) / 60000.0)
        rec.battery = D.clamp(rec.battery + mins * rec.cfg.solarChargePerMinute, 0.0, 100.0)
    end
    rec.updatedAt = t
    return changed
end

local function ensure(netId, cfg)
    local rec = carriers[netId]
    if not rec then
        rec = {
            netId = netId, cfg = cfg, battery = 100.0, updatedAt = now(),
            airborne = false, piloting = false, pilot = nil, pilotName = nil,
            droneNet = nil, kind = cfg.kind or 'police', state = 'docked',
            lost = false, respawnAt = nil, cooldownUntil = nil,
            viewers = {},
        }
        carriers[netId] = rec
    else
        refreshSolar(rec)
    end
    return rec
end

local function pushState(rec)
    local veh = entityOf(rec.netId)
    if veh == 0 then return end
    local respawnSec = rec.lost and remainingSeconds(rec.respawnAt) or 0
    local cooldownSec = (not rec.airborne and not rec.lost) and remainingSeconds(rec.cooldownUntil) or 0
    Entity(veh).state:set('cxDroneCarrier', {
        carrier = rec.netId,
        label = rec.cfg.label or 'Drone Carrier',
        airborne = rec.airborne == true,
        piloting = rec.piloting == true,
        pilot = rec.pilot,
        pilotName = rec.pilotName,
        droneNet = rec.droneNet,
        kind = rec.kind,
        battery = math.floor(rec.battery + 0.5),
        state = rec.state,
        lost = rec.lost == true,
        autoRespawn = rec.cfg.autoRespawn ~= false,
        respawnSeconds = respawnSec,
        cooldownSeconds = cooldownSec,
    }, true)
end

local function notifyViewersForPilot(rec)
    if not rec.piloting or not rec.pilot then return end
    for vsrc in pairs(rec.viewers) do
        if vsrc ~= rec.pilot and GetPlayerName(tostring(vsrc)) then
            TriggerClientEvent(RESOURCE .. ':feed:viewerJoin', rec.pilot, vsrc, rec.netId)
        end
    end
end

local function stopPilotStream(pilot, netId, viewers)
    if not pilot or not GetPlayerName(tostring(pilot)) then return end
    for vsrc in pairs(viewers or {}) do
        TriggerClientEvent(RESOURCE .. ':feed:viewerLeave', pilot, vsrc, netId)
    end
end

function CS.canLaunch(src, netId)
    local veh, cfg = CS.resolve(src, netId)
    if not veh then return nil, nil, 'UNAVAILABLE' end
    local ped = GetPlayerPed(src)
    if ped == 0 then return nil, nil, 'UNAVAILABLE' end
    local inVeh = GetVehiclePedIsIn(ped, false)
    if inVeh ~= 0 and inVeh ~= veh then return nil, nil, 'ON_FOOT' end
    if inVeh == veh then
        if not cfg.pilotInside then return nil, nil, 'ON_FOOT' end
        if GetPedInVehicleSeat(veh, -1) == ped then
            local vel = GetEntityVelocity(veh)
            if #vector3(vel.x, vel.y, vel.z) > 1.5 then return nil, nil, 'CARRIER_MOVING' end
        end
    else
        if #(GetEntityCoords(ped) - GetEntityCoords(veh)) > (cfg.launchRange or 10.0) + 2.0 then
            return nil, nil, 'TOO_FAR'
        end
    end
    local rec = ensure(netId, cfg)
    if rec.airborne and rec.pilot ~= src then
        return nil, nil, 'CARRIER_BUSY'
    end
    if not rec.airborne then
        if rec.lost then
            local rem = remainingSeconds(rec.respawnAt)
            if rem > 0 then
                return nil, nil, 'CARRIER_RESPAWN_COOLDOWN', { seconds = rem }
            end
            return nil, nil, 'CARRIER_NO_DRONE'
        end
        local cool = remainingSeconds(rec.cooldownUntil)
        if cool > 0 then
            return nil, nil, 'CARRIER_COOLDOWN', { seconds = cool }
        end
    end
    return veh, cfg, nil, rec
end

function CS.batteryOf(netId, cfg)
    local rec = ensure(netId, cfg)
    return rec.battery
end

function CS.onLaunch(src, netId, cfg, session)
    local rec = ensure(netId, cfg)
    rec.airborne = true
    rec.piloting = true
    rec.pilot = src
    rec.pilotName = GetPlayerName(tostring(src)) or ('Unit ' .. src)
    rec.droneNet = NetworkGetNetworkIdFromEntity(session.entity)
    rec.kind = session.kind
    rec.battery = session.battery
    rec.state = session.state or 'flying'
    rec.lost = false
    rec.respawnAt = nil
    rec.cooldownUntil = nil
    rec.updatedAt = now()
    pushState(rec)
    notifyViewersForPilot(rec)
end

function CS.onUpdate(session, piloting)
    local netId = session and session.carrier
    if not netId then return end
    local rec = carriers[netId]
    if not rec or rec.pilot ~= session.src then return end
    local wasPiloting = rec.piloting
    rec.battery = session.battery or rec.battery
    rec.state = session.state or rec.state
    if piloting ~= nil then rec.piloting = piloting == true end
    rec.updatedAt = now()
    pushState(rec)
    if rec.piloting and not wasPiloting then
        notifyViewersForPilot(rec)
    elseif not rec.piloting and wasPiloting then
        stopPilotStream(rec.pilot, rec.netId, rec.viewers)
    end
end

function CS.onRelease(session, reason)
    local netId = session and session.carrier
    if not netId then return end
    local rec = carriers[netId]
    if not rec or rec.pilot ~= session.src then return end
    if rec.piloting then stopPilotStream(rec.pilot, rec.netId, rec.viewers) end
    local t = now()
    local isLoss = LOSS_REASONS[reason] == true
    local cfg = rec.cfg
    local launchCooldown = math.max(0, tonumber(cfg.launchCooldownSeconds) or 0)
    local respawnCooldown = math.max(0, tonumber(cfg.respawnCooldownSeconds) or 0)

    rec.airborne = false
    rec.piloting = false
    rec.pilot = nil
    rec.pilotName = nil
    rec.droneNet = nil

    if isLoss then
        if cfg.autoRespawn == false then
            rec.lost = true
            rec.respawnAt = nil
            rec.cooldownUntil = nil
            rec.battery = 0.0
            rec.state = 'destroyed'
        elseif respawnCooldown > 0 then
            rec.lost = true
            rec.respawnAt = t + math.floor(respawnCooldown * 1000)
            rec.cooldownUntil = nil
            rec.battery = 0.0
            rec.state = 'destroyed'
        else
            rec.lost = false
            rec.respawnAt = nil
            rec.cooldownUntil = launchCooldown > 0 and (t + math.floor(launchCooldown * 1000)) or nil
            rec.battery = 100.0
            rec.state = 'docked'
        end
    else
        rec.lost = false
        rec.respawnAt = nil
        rec.battery = session.battery or rec.battery
        rec.state = 'docked'
        if (reason == 'docked' or reason == 'stowed') and launchCooldown > 0 then
            rec.cooldownUntil = t + math.floor(launchCooldown * 1000)
        else
            rec.cooldownUntil = nil
        end
    end

    rec.updatedAt = t
    pushState(rec)
end

RegisterNetEvent(RESOURCE .. ':dock', function(data)
    local src = source
    if type(data) ~= 'table' then return end
    local session = DroneServer and DroneServer.sessions and DroneServer.sessions[src]
    if not session then return end
    local netId = math.tointeger(data.carrier) or session.carrier
    local veh, cfg = CS.resolve(src, netId)
    if not veh then return end
    if not session.entity or not DoesEntityExist(session.entity) then return end
    if #(GetEntityCoords(session.entity) - GetEntityCoords(veh)) > 6.0 then return end
    local rec = ensure(netId, cfg)
    if rec.airborne and rec.pilot ~= src then return end
    session.carrier = netId
    rec.pilot = src
    CS.onRelease(session, 'docked')
    DroneServer.finish(src, 'docked')
end)

local function unwatch(src)
    local prev = viewerCarrier[src]
    if not prev then return end
    viewerCarrier[src] = nil
    local rec = carriers[prev]
    if rec and rec.viewers[src] then
        rec.viewers[src] = nil
        if rec.piloting and rec.pilot and GetPlayerName(tostring(rec.pilot)) then
            TriggerClientEvent(RESOURCE .. ':feed:viewerLeave', rec.pilot, src, prev)
        end
    end
end

RegisterNetEvent(RESOURCE .. ':feed:watch', function(netId)
    local src = source
    if not (C.feed and C.feed.enabled) then return end
    netId = math.tointeger(netId)
    local veh, cfg = CS.resolve(src, netId)
    if not veh then return end
    local ped = GetPlayerPed(src)
    if ped == 0 or #(GetEntityCoords(ped) - GetEntityCoords(veh)) > ((cfg.screen and cfg.screen.range or 18.0) + 6.0) then return end
    local rec = ensure(netId, cfg)
    pushState(rec)
    if viewerCarrier[src] == netId then return end
    unwatch(src)
    local count = 0
    for _ in pairs(rec.viewers) do count = count + 1 end
    if count >= (C.feed.maxViewers or 6) then return end
    rec.viewers[src] = true
    viewerCarrier[src] = netId
    if rec.piloting and rec.pilot and rec.pilot ~= src and GetPlayerName(tostring(rec.pilot)) then
        TriggerClientEvent(RESOURCE .. ':feed:viewerJoin', rec.pilot, src, netId)
    end
end)

RegisterNetEvent(RESOURCE .. ':feed:unwatch', function()
    unwatch(source)
end)

local function validSignal(sig)
    if type(sig) ~= 'table' then return false end
    local t = sig.type
    return t == 'offer' or t == 'answer' or t == 'candidate'
end

RegisterNetEvent(RESOURCE .. ':feed:signalToViewer', function(data)
    local src = source
    if type(data) ~= 'table' or not validSignal(data.signal) then return end
    local to = math.tointeger(data.to)
    local netId = math.tointeger(data.carrier)
    if not to or not netId then return end
    local rec = carriers[netId]
    if not rec or rec.pilot ~= src or not rec.piloting or not rec.viewers[to] then return end
    if GetPlayerName(tostring(to)) then
        TriggerClientEvent(RESOURCE .. ':feed:signalToViewer', to, src, netId, data.signal)
    end
end)

RegisterNetEvent(RESOURCE .. ':feed:signalToPilot', function(data)
    local src = source
    if type(data) ~= 'table' or not validSignal(data.signal) then return end
    local to = math.tointeger(data.to)
    local netId = math.tointeger(data.carrier)
    if not to or not netId then return end
    local rec = carriers[netId]
    if not rec or rec.pilot ~= to or not rec.piloting or not rec.viewers[src] then return end
    if GetPlayerName(tostring(to)) then
        TriggerClientEvent(RESOURCE .. ':feed:signalToPilot', to, src, netId, data.signal)
    end
end)

AddEventHandler('playerDropped', function()
    unwatch(source)
end)

exports('ResetCarrierDrone', function(netId)
    netId = math.tointeger(netId)
    if not netId then return false end
    local rec = carriers[netId]
    if not rec then return false end
    rec.lost = false
    rec.respawnAt = nil
    rec.cooldownUntil = nil
    rec.battery = 100.0
    if not rec.airborne then rec.state = 'docked' end
    rec.updatedAt = now()
    pushState(rec)
    return true
end)

CreateThread(function()
    while true do
        Wait(1000)
        for netId, rec in pairs(carriers) do
            if entityOf(netId) == 0 then
                if rec.piloting and rec.pilot then stopPilotStream(rec.pilot, netId, rec.viewers) end
                for vsrc in pairs(rec.viewers) do
                    if viewerCarrier[vsrc] == netId then viewerCarrier[vsrc] = nil end
                end
                carriers[netId] = nil
            else
                local before = math.floor(rec.battery + 0.5)
                local changed = refreshSolar(rec)
                if changed or (not rec.airborne and not rec.lost and math.floor(rec.battery + 0.5) ~= before) then
                    pushState(rec)
                end
            end
        end
    end
end)
