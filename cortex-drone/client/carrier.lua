local C, U = Config, DroneUtil
local DC = DroneClient
local RESOURCE = GetCurrentResourceName()
local DRONE_MODEL = joaat(C.model)

DroneCarrier = {}
local CR = DroneCarrier

local byHash = {}
local hasCarriers = false
for name, cfg in pairs(C.carriers or {}) do
    if type(cfg) == 'table' then
        local hash = type(name) == 'number' and name or joaat(tostring(name))
        cfg.hash = hash
        cfg.modelName = tostring(name)
        byHash[hash] = cfg
        hasCarriers = true
    end
end

local GetEntityModel = GetEntityModel
local DoesEntityExist = DoesEntityExist
local NetworkGetEntityIsNetworked = NetworkGetEntityIsNetworked
local NetworkGetNetworkIdFromEntity = NetworkGetNetworkIdFromEntity
local GetEntityCoords = GetEntityCoords
local GetFinalRenderedCamCoord = GetFinalRenderedCamCoord
local PlayerPedId = PlayerPedId
local GetGamePool = GetGamePool
local GetGameTimer = GetGameTimer
local GetEntityBoneIndexByName = GetEntityBoneIndexByName
local boneCache = {}

function CR.configFor(veh)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return nil end
    return byHash[GetEntityModel(veh)]
end

function CR.isRearDeployed(veh, cfg)
    if not cfg or not cfg.requireRoofDownForScreen then return true end
    local model = cfg.hash or GetEntityModel(veh)
    local cached = boneCache[model]
    if not cached then
        cached = {
            wb = GetEntityBoneIndexByName(veh, 'misc_whiteboard'),
            s1 = GetEntityBoneIndexByName(veh, 'misc_slide1'),
        }
        boneCache[model] = cached
    end
    local idx = cached.wb
    if idx ~= -1 then
        local w = GetWorldPositionOfEntityBone(veh, idx)
        local loc = GetOffsetFromEntityGivenWorldCoords(veh, w.x, w.y, w.z)
        if loc.y > -3.12 then return false end
        local s1 = cached.s1
        if s1 ~= -1 then
            local sw = GetWorldPositionOfEntityBone(veh, s1)
            local sloc = GetOffsetFromEntityGivenWorldCoords(veh, sw.x, sw.y, sw.z)
            return sloc.x > 0.22
        end
        return true
    end
    local st = GetConvertibleRoofState(veh)
    return st == 2 or st == 4 or st == 6
end

function CR.padWorld(veh, cfg, rest)
    cfg = cfg or CR.configFor(veh)
    if not cfg or not cfg.pad then return nil end
    local p = cfg.pad
    local lift = tonumber(rest) or (Autopilot and Autopilot.restOf and Autopilot.restOf(DRONE_MODEL)) or 0.078
    local pos = GetOffsetFromEntityInWorldCoords(veh, p.x + 0.0, p.y + 0.0, p.z + DroneDock.lift(cfg, veh) + lift)
    local heading = (GetEntityHeading(veh) + (p.heading or 0.0)) % 360.0
    return pos, heading
end

function CR.findForLaunch(ped)
    if not hasCarriers then return nil end
    local inVeh = GetVehiclePedIsIn(ped, false)
    if inVeh ~= 0 then
        local cfg = CR.configFor(inVeh)
        if cfg and cfg.pilotInside and NetworkGetEntityIsNetworked(inVeh) then
            local netId = NetworkGetNetworkIdFromEntity(inVeh)
            if netId > 0 then return inVeh, netId, cfg, true end
        end
        return nil
    end
    local pos = GetEntityCoords(ped)
    local bestVeh, bestNet, bestCfg, bestDist
    for _, veh in ipairs(GetGamePool('CVehicle')) do
        if DoesEntityExist(veh) and NetworkGetEntityIsNetworked(veh) then
            local cfg = CR.configFor(veh)
            if cfg then
                local d = #(GetEntityCoords(veh) - pos)
                if d <= (cfg.launchRange or 10.0) and (not bestDist or d < bestDist) then
                    local netId = NetworkGetNetworkIdFromEntity(veh)
                    if netId > 0 then
                        bestVeh, bestNet, bestCfg, bestDist = veh, netId, cfg, d
                    end
                end
            end
        end
    end
    if bestVeh then return bestVeh, bestNet, bestCfg, false end
    return nil
end

function CR.entityFromNet(netId)
    if not netId or netId <= 0 or not NetworkDoesEntityExistWithNetworkId(netId) then return 0 end
    local veh = NetToVeh(netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return 0 end
    return veh
end

function CR.nearPad(drone, pos)
    if not hasCarriers or not DoesEntityExist(drone) then return nil end
    pos = pos or GetEntityCoords(drone)
    local rest = Autopilot and Autopilot.rest and Autopilot.rest(drone) or 0.078
    local s = DC.session
    local candidates = {}
    if s and s.carrier then
        local veh = CR.entityFromNet(s.carrier)
        if veh ~= 0 then candidates[1] = veh end
    end
    for _, veh in ipairs(GetGamePool('CVehicle')) do
        if veh ~= candidates[1] and DoesEntityExist(veh) and NetworkGetEntityIsNetworked(veh) and CR.configFor(veh) then
            candidates[#candidates + 1] = veh
        end
    end
    for _, veh in ipairs(candidates) do
        local cfg = CR.configFor(veh)
        if cfg then
            local padPos, heading = CR.padWorld(veh, cfg, rest)
            if padPos then
                local horiz = math.sqrt((pos.x - padPos.x) ^ 2 + (pos.y - padPos.y) ^ 2)
                local vert = math.abs(pos.z - padPos.z)
                if horiz <= (cfg.dockRange or 1.25) and vert <= (cfg.dockVertical or 0.75) then
                    local netId = NetworkGetNetworkIdFromEntity(veh)
                    if netId > 0 then
                        return veh, netId, cfg, padPos, heading
                    end
                end
            end
        end
    end
    return nil
end

function CR.dock(veh, netId)
    TriggerServerEvent(RESOURCE .. ':dock', { carrier = netId })
end

-- =========================================================================
-- Docked visual roof drone prop (local, non-colliding, attached to roof pad)
-- =========================================================================
local roofProps = {}
local PROP_RANGE = 110.0

local function deleteRoofProp(veh)
    local prop = roofProps[veh]
    roofProps[veh] = nil
    if prop and DoesEntityExist(prop) then
        DetachEntity(prop, false, false)
        SetEntityAsMissionEntity(prop, true, true)
        DeleteEntity(prop)
    end
end

local function seatRoofProp(prop, veh, cfg, rest)
    local p = cfg.pad
    AttachEntityToEntity(prop, veh, 0, p.x + 0.0, p.y + 0.0, p.z + DroneDock.lift(cfg, veh) + rest, 0.0, 0.0, (p.heading or 0.0) + 0.0, false, false, false, false, 2, true)
end

function CR.reseat(veh)
    local prop = roofProps[veh]
    if not prop or not DoesEntityExist(prop) then return end
    local cfg = CR.configFor(veh)
    if not cfg or not cfg.pad then return end
    seatRoofProp(prop, veh, cfg, Autopilot and Autopilot.restOf and Autopilot.restOf(DRONE_MODEL) or 0.078)
end

local function ensureRoofProp(veh, cfg)
    local existing = roofProps[veh]
    if existing and DoesEntityExist(existing) then return end
    if not HasModelLoaded(DRONE_MODEL) then
        RequestModel(DRONE_MODEL)
        local deadline = GetGameTimer() + 2000
        while not HasModelLoaded(DRONE_MODEL) and GetGameTimer() < deadline do Wait(25) end
        if not HasModelLoaded(DRONE_MODEL) then return end
    end
    local rest = Autopilot and Autopilot.restOf and Autopilot.restOf(DRONE_MODEL) or 0.078
    local padPos, heading = CR.padWorld(veh, cfg, rest)
    if not padPos then return end
    local prop = CreateVehicle(DRONE_MODEL, padPos.x, padPos.y, padPos.z, heading, false, false)
    if not prop or prop == 0 then return end
    SetEntityAsMissionEntity(prop, true, true)
    SetEntityCollision(prop, false, false)
    SetEntityInvincible(prop, true)
    SetVehicleDoorsLocked(prop, 2)
    SetVehicleEngineOn(prop, false, true, true)
    SetHeliBladesSpeed(prop, 0.0)
    local kindCfg = C.types[cfg.kind or 'police']
    if kindCfg and kindCfg.colours then
        SetVehicleColours(prop, kindCfg.colours[1], kindCfg.colours[2])
    end
    seatRoofProp(prop, veh, cfg, rest)
    roofProps[veh] = prop
end

-- =========================================================================
-- PolaPC Live Drone Feed Monitor (DUI + WebRTC Viewer & Pilot Broadcaster)
-- =========================================================================
local MONITOR_TXD = 'cxdrone_monitor'
local MONITOR_TEX = 'polapc'
local monitorTxd = nil
local monitorDui = nil
local monitorReady = false
local monitorQueue = {}
local activeScreen = nil -- { veh, netId, cfg }
local watchedNet = nil
local lastSentSig = nil
local myServerId = GetPlayerServerId(PlayerId())
local OWN_VIEWER = 0
local OWN_LINGER = 2500
local ownLink = nil
local ownSeenAt = 0
local pendingViewers = {}

local function feedSendNui(action, data)
    SendNUIMessage({ action = action, data = data })
end

local function sendDui(msg)
    if not monitorDui then return end
    local encoded = json.encode(msg)
    if monitorReady then
        SendDuiMessage(monitorDui, encoded)
    elseif #monitorQueue < 64 then
        monitorQueue[#monitorQueue + 1] = encoded
    end
end

function CR.onPilotStart()
    if C.feed and C.feed.enabled then
        feedSendNui('feed:config', {
            width = C.feed.width or 640,
            height = C.feed.height or 360,
            fps = C.feed.fps or 15,
            bitrate = C.feed.bitrate or 750000,
            iceServers = C.feed.iceServers,
            debug = C.debug == true or CR.feedDebug == true,
        })
    end
    if not DC.piloting or not next(pendingViewers) then return end
    local carrier = DC.session and DC.session.carrier
    local waiting = pendingViewers
    pendingViewers = {}
    for viewer, netId in pairs(waiting) do
        if netId == carrier then feedSendNui('feed:viewerJoin', { viewer = viewer, carrier = netId }) end
    end
end

local function stopOwnLink()
    if not ownLink then return end
    feedSendNui('feed:viewerLeave', { viewer = OWN_VIEWER, carrier = ownLink })
    ownLink = nil
    sendDui({ type = 'disconnect' })
end

local function startOwnLink(netId)
    if ownLink == netId then return end
    stopOwnLink()
    ownLink = netId
    CR.onPilotStart()
    feedSendNui('feed:viewerJoin', { viewer = OWN_VIEWER, carrier = netId })
end

function CR.onPilotStop()
    ownLink = nil
    pendingViewers = {}
    sendDui({ type = 'disconnect' })
    feedSendNui('feed:stop', {})
end

function CR.devState()
    return {
        piloting = DC.piloting == true, ownLink = ownLink or false, watched = watchedNet or false,
        screen = activeScreen and activeScreen.netId or false, own = activeScreen and activeScreen.own == true or false,
        dui = monitorDui ~= nil, ready = monitorReady,
    }
end

local function screenInView(veh, screen, cam)
    local pos = GetEntityCoords(veh)
    local centre = GetOffsetFromEntityInWorldCoords(veh, screen.centre[1], screen.centre[2], screen.centre[3])
    local normal = GetOffsetFromEntityInWorldCoords(veh, screen.normal[1], screen.normal[2], screen.normal[3]) - pos
    local view = cam - centre
    if view.x * normal.x + view.y * normal.y + view.z * normal.z <= 0.0 then return false end
    local onScreen = GetScreenCoordFromWorldCoord(centre.x, centre.y, centre.z)
    return onScreen == true or onScreen == 1
end

local function ensureMonitorDui()
    if monitorDui then return monitorDui end
    if not monitorTxd then monitorTxd = CreateRuntimeTxd(MONITOR_TXD) end
    local w = (C.feed and C.feed.width) or 640
    local h = (C.feed and C.feed.height) or 360
    monitorReady = false
    monitorQueue = {}
    local debug = (C.debug == true or CR.feedDebug == true) and '&debug=1' or ''
    monitorDui = CreateDui(('nui://%s/web/dist/monitor.html?resource=%s%s'):format(RESOURCE, RESOURCE, debug), w, h)
    CreateRuntimeTextureFromDuiHandle(monitorTxd, MONITOR_TEX, GetDuiHandle(monitorDui))
    return monitorDui
end

local function destroyMonitorDui()
    if watchedNet then
        TriggerServerEvent(RESOURCE .. ':feed:unwatch')
        watchedNet = nil
    end
    if ownLink then
        feedSendNui('feed:viewerLeave', { viewer = OWN_VIEWER, carrier = ownLink })
        ownLink = nil
    end
    activeScreen = nil
    lastSentSig = nil
    monitorReady = false
    monitorQueue = {}
    if monitorDui then
        pcall(DestroyDui, monitorDui)
        monitorDui = nil
    end
end

RegisterNUICallback('monitorReady', function(_, cb)
    monitorReady = true
    for i = 1, #monitorQueue do
        if monitorDui then SendDuiMessage(monitorDui, monitorQueue[i]) end
    end
    monitorQueue = {}
    lastSentSig = nil
    cb({ ok = true })
end)

RegisterNUICallback('feedPilotSignal', function(data, cb)
    if DC.piloting and type(data) == 'table' then
        if tonumber(data.to) == OWN_VIEWER then
            if ownLink and tonumber(data.carrier) == ownLink then
                sendDui({ type = 'signal', from = myServerId, carrier = ownLink, signal = data.signal })
            end
        else
            TriggerServerEvent(RESOURCE .. ':feed:signalToViewer', data)
        end
    end
    cb({ ok = true })
end)

RegisterNUICallback('feedViewerSignal', function(data, cb)
    if type(data) == 'table' then
        if ownLink and tonumber(data.to) == myServerId and tonumber(data.carrier) == ownLink then
            feedSendNui('feed:signal', { from = OWN_VIEWER, carrier = ownLink, signal = data.signal })
        else
            TriggerServerEvent(RESOURCE .. ':feed:signalToPilot', data)
        end
    end
    cb({ ok = true })
end)

RegisterNetEvent(RESOURCE .. ':feed:viewerJoin', function(viewerSrc, carrierNet)
    if not DC.piloting then
        pendingViewers[viewerSrc] = carrierNet
        return
    end
    CR.onPilotStart()
    feedSendNui('feed:viewerJoin', { viewer = viewerSrc, carrier = carrierNet })
end)

RegisterNetEvent(RESOURCE .. ':feed:viewerLeave', function(viewerSrc, carrierNet)
    pendingViewers[viewerSrc] = nil
    feedSendNui('feed:viewerLeave', { viewer = viewerSrc, carrier = carrierNet })
end)

RegisterNetEvent(RESOURCE .. ':feed:signalToPilot', function(fromSrc, carrierNet, signal)
    if not DC.piloting then return end
    feedSendNui('feed:signal', { from = fromSrc, carrier = carrierNet, signal = signal })
end)

RegisterNetEvent(RESOURCE .. ':feed:signalToViewer', function(fromSrc, carrierNet, signal)
    if not monitorDui or watchedNet ~= carrierNet then return end
    sendDui({ type = 'signal', from = fromSrc, carrier = carrierNet, signal = signal })
end)

local function pushMonitorState(veh, netId, cfg, own)
    local st = Entity(veh).state.cxDroneCarrier
    local stPilot = st and tonumber(st.pilot)
    local pilotId = (stPilot and stPilot > 0) and stPilot or (own and myServerId or nil)
    local payload = {
        carrier = netId,
        label = (st and st.label) or cfg.label or 'Drone Tahoe',
        airborne = own or (st and st.airborne == true) or false,
        piloting = own or (st and st.piloting == true) or false,
        pilot = pilotId,
        pilotName = (st and type(st.pilotName) == 'string' and st.pilotName ~= '' and st.pilotName) or (own and GetPlayerName(PlayerId()) or nil),
        battery = (st and st.battery) or 100,
        state = (st and st.state) or (own and 'flying' or 'docked'),
        lost = not own and (st and st.lost == true) or false,
        autoRespawn = st and st.autoRespawn ~= false or (cfg.autoRespawn ~= false),
        respawnSeconds = (st and st.respawnSeconds) or 0,
        cooldownSeconds = (st and st.cooldownSeconds) or 0,
        iceServers = C.feed and C.feed.iceServers or nil,
    }
    local sig = table.concat({
        tostring(netId), tostring(payload.airborne), tostring(payload.piloting),
        tostring(payload.pilot), tostring(payload.pilotName), tostring(payload.battery), tostring(payload.state),
        tostring(payload.lost), tostring(payload.autoRespawn), tostring(payload.respawnSeconds), tostring(payload.cooldownSeconds),
    }, '|')
    if sig ~= lastSentSig then
        lastSentSig = sig
        sendDui({ type = 'state', state = payload })
    end
end

-- =========================================================================
-- Rear command console interaction (lib.thing on key K so it never collides
-- with E on trunk/whiteboard or G on rear tray toggle)
-- =========================================================================
local consoleThing = nil
local consoleAdded = {}

local function consoleKey()
    for _, cfg in pairs(byHash) do
        if cfg.console and type(cfg.console.key) == 'string' and cfg.console.key ~= '' then
            return cfg.console.key
        end
    end
    return 'K'
end

local function consoleRange()
    for _, cfg in pairs(byHash) do
        if cfg.console and tonumber(cfg.console.range) then
            return tonumber(cfg.console.range)
        end
    end
    return 3.0
end

local function initConsoleThing()
    if consoleThing or not (lib and lib.thing) then return end
    local r = consoleRange()
    local ok, thing = pcall(lib.thing, {
        id = 'cortex_drone_carrier_launch',
        range = r,
        markerRange = r,
        verbs = {
            {
                id = 'launch',
                key = consoleKey(),
                label = function(ctx)
                    local s = DC.session
                    if s and s.carrier then return L('prompt.reconnectRoof') end
                    return L('prompt.launchRoof')
                end,
                can = function(ctx)
                    local veh = ctx.entity
                    if DC.piloting or not DoesEntityExist(veh) or GetEntitySpeed(veh) > 1.0 then return false end
                    local cfg = CR.configFor(veh)
                    if not cfg then return false end
                    if not CR.isRearDeployed(veh, cfg) then return false end
                    local st = Entity(veh).state.cxDroneCarrier
                    if st and st.airborne and st.pilot and st.pilot ~= myServerId then return false end
                    return true
                end,
                run = function(ctx)
                    local veh = ctx.entity
                    local cfg = CR.configFor(veh)
                    if not cfg or not NetworkGetEntityIsNetworked(veh) then return end
                    local netId = NetworkGetNetworkIdFromEntity(veh)
                    if netId > 0 and DC.deploy then
                        DC.deploy(cfg.kind or 'police', false, netId)
                    end
                end,
            },
        },
    })
    if ok then consoleThing = thing end
end

if hasCarriers then
    local trackedCarriers = {}
    local seenProps, seenConsole, seenDocks = {}, {}, {}
    local screenRunning = false

    local function ensureScreenLoop()
        if screenRunning then return end
        screenRunning = true
        CreateThread(function()
            while not DC.stopped do
                local scr = activeScreen
                if not scr or not monitorDui then break end
                if DoesEntityExist(scr.veh) then
                    if CR.isRearDeployed(scr.veh, scr.cfg) and IsEntityOnScreen(scr.veh) then
                        local s = scr.cfg.screen
                        local veh = scr.veh
                        local pos = GetEntityCoords(veh)
                        local centre = GetOffsetFromEntityInWorldCoords(veh, s.centre[1], s.centre[2], s.centre[3])
                        local normal = GetOffsetFromEntityInWorldCoords(veh, s.normal[1], s.normal[2], s.normal[3]) - pos
                        local view = GetFinalRenderedCamCoord() - centre
                        if view.x * normal.x + view.y * normal.y + view.z * normal.z > 0.0 then
                            local tl = GetOffsetFromEntityInWorldCoords(veh, s.tl[1], s.tl[2], s.tl[3])
                            local tr = GetOffsetFromEntityInWorldCoords(veh, s.tr[1], s.tr[2], s.tr[3])
                            local br = GetOffsetFromEntityInWorldCoords(veh, s.br[1], s.br[2], s.br[3])
                            local bl = GetOffsetFromEntityInWorldCoords(veh, s.bl[1], s.bl[2], s.bl[3])
                            DrawSpritePoly(tl.x, tl.y, tl.z, tr.x, tr.y, tr.z, br.x, br.y, br.z, 255, 255, 255, 255, MONITOR_TXD, MONITOR_TEX,
                                0.0, 0.0, 1.0, 1.0, 0.0, 1.0, 1.0, 1.0, 1.0)
                            DrawSpritePoly(br.x, br.y, br.z, bl.x, bl.y, bl.z, tl.x, tl.y, tl.z, 255, 255, 255, 255, MONITOR_TXD, MONITOR_TEX,
                                1.0, 1.0, 1.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0)
                            DrawSpritePoly(tl.x, tl.y, tl.z, br.x, br.y, br.z, tr.x, tr.y, tr.z, 255, 255, 255, 255, MONITOR_TXD, MONITOR_TEX,
                                0.0, 0.0, 1.0, 1.0, 1.0, 1.0, 1.0, 0.0, 1.0)
                            DrawSpritePoly(br.x, br.y, br.z, tl.x, tl.y, tl.z, bl.x, bl.y, bl.z, 255, 255, 255, 255, MONITOR_TXD, MONITOR_TEX,
                                1.0, 1.0, 1.0, 0.0, 0.0, 1.0, 0.0, 1.0, 1.0)
                        end
                    end
                    Wait(0)
                else
                    Wait(100)
                end
            end
            screenRunning = false
        end)
    end

    AddStateBagChangeHandler('cxDroneCarrier', nil, function(bagName, _, value)
        local entity = GetEntityFromStateBagName(bagName)
        if entity == 0 or not DoesEntityExist(entity) then return end
        local cfg = byHash[GetEntityModel(entity)]
        if cfg then trackedCarriers[entity] = cfg end
    end)

    local function discoverCarriers()
        local pool = GetGamePool('CVehicle')
        local count = #pool
        local chunk = DC.piloting and 16 or 32
        for i = 1, count do
            local veh = pool[i]
            local cfg = byHash[GetEntityModel(veh)]
            if cfg and NetworkGetEntityIsNetworked(veh) then
                trackedCarriers[veh] = cfg
            end
            if i % chunk == 0 and i < count then
                Wait(0)
                if DC.stopped then return end
            end
        end
    end

    CreateThread(function()
        Wait(1000)
        initConsoleThing()
        local nextDiscover = 0
        while not DC.stopped do
            local now = GetGameTimer()
            if now >= nextDiscover then
                nextDiscover = now + (DC.piloting and 6000 or 3000)
                discoverCarriers()
                if DC.stopped then break end
            end

            if next(trackedCarriers) == nil and not activeScreen and next(roofProps) == nil and next(consoleAdded) == nil then
                Wait(1000)
            else
                local ped = PlayerPedId()
                local ppos = GetEntityCoords(ped)
                local piloting = DC.piloting == true
                local eye = piloting and GetFinalRenderedCamCoord() or ppos
                local ownNet = piloting and DC.session and DC.session.carrier or nil
                for k in pairs(seenProps) do seenProps[k] = nil end
                for k in pairs(seenConsole) do seenConsole[k] = nil end
                for k in pairs(seenDocks) do seenDocks[k] = nil end
                local bestScreen, bestScreenDist

                for veh, cfg in pairs(trackedCarriers) do
                    if not DoesEntityExist(veh) or not NetworkGetEntityIsNetworked(veh) then
                        trackedCarriers[veh] = nil
                    else
                        local vpos = GetEntityCoords(veh)
                        local dist = #(vpos - ppos)
                        local eyeDist = piloting and #(vpos - eye) or dist
                        if dist <= PROP_RANGE or eyeDist <= PROP_RANGE then
                            local st = Entity(veh).state.cxDroneCarrier
                            local airborne = st and st.airborne == true
                            local lost = st and st.lost == true
                            if DroneDock.ensure(veh, cfg) then
                                seenDocks[veh] = true
                                DroneDock.update(veh, cfg, st)
                            end
                            if not airborne and not lost then
                                seenProps[veh] = true
                                ensureRoofProp(veh, cfg)
                            elseif roofProps[veh] then
                                deleteRoofProp(veh)
                            end

                            local roofDown = CR.isRearDeployed(veh, cfg)
                            if cfg.console and roofDown and dist <= 8.0 and consoleThing then
                                local cpos = GetOffsetFromEntityInWorldCoords(veh, cfg.console.x, cfg.console.y, cfg.console.z)
                                local pedLoc = GetOffsetFromEntityGivenWorldCoords(veh, ppos.x, ppos.y, ppos.z)
                                local cRange = (cfg.console.range or 3.0) + (consoleAdded[veh] and 0.5 or 0.0)
                                if pedLoc.y <= cfg.console.y + 1.25 and #(cpos - ppos) <= cRange then
                                    seenConsole[veh] = true
                                    if not consoleAdded[veh] then
                                        if consoleThing:add(veh, { key = veh, anchor = { offset = vector3(cfg.console.x, cfg.console.y, cfg.console.z) } }) then
                                            consoleAdded[veh] = true
                                        end
                                    end
                                end
                            end

                            if cfg.screen and (C.feed == nil or C.feed.enabled ~= false) and roofDown and eyeDist <= (cfg.screen.range or 18.0) then
                                if not bestScreenDist or eyeDist < bestScreenDist then
                                    local netId = NetworkGetNetworkIdFromEntity(veh)
                                    if netId > 0 then
                                        bestScreen = { veh = veh, netId = netId, cfg = cfg, own = netId == ownNet }
                                        bestScreenDist = eyeDist
                                    end
                                end
                            end
                        end
                    end
                end

                for veh in pairs(roofProps) do
                    if not seenProps[veh] then deleteRoofProp(veh) end
                end
                DroneDock.sweep(seenDocks)
                for veh in pairs(consoleAdded) do
                    if not seenConsole[veh] then
                        if consoleThing then pcall(consoleThing.remove, consoleThing, veh) end
                        consoleAdded[veh] = nil
                    end
                end

                if bestScreen then
                    activeScreen = bestScreen
                    ensureMonitorDui()
                    ensureScreenLoop()
                    pushMonitorState(bestScreen.veh, bestScreen.netId, bestScreen.cfg, bestScreen.own)
                    if bestScreen.own then
                        if watchedNet then
                            TriggerServerEvent(RESOURCE .. ':feed:unwatch')
                            watchedNet = nil
                            sendDui({ type = 'disconnect' })
                        end
                        local t = GetGameTimer()
                        if screenInView(bestScreen.veh, bestScreen.cfg.screen, eye) then
                            ownSeenAt = t
                            startOwnLink(bestScreen.netId)
                        elseif ownLink and t - ownSeenAt > OWN_LINGER then
                            stopOwnLink()
                        end
                    else
                        stopOwnLink()
                        if watchedNet ~= bestScreen.netId then
                            if watchedNet then sendDui({ type = 'disconnect' }) end
                            watchedNet = bestScreen.netId
                            TriggerServerEvent(RESOURCE .. ':feed:watch', bestScreen.netId)
                        end
                    end
                elseif activeScreen then
                    stopOwnLink()
                    if watchedNet then
                        TriggerServerEvent(RESOURCE .. ':feed:unwatch')
                        watchedNet = nil
                    end
                    sendDui({ type = 'disconnect' })
                    activeScreen = nil
                    lastSentSig = nil
                end

                Wait(400)
            end
        end
    end)
end

AddEventHandler('onClientResourceStop', function(name)
    if name ~= RESOURCE then return end
    for veh in pairs(roofProps) do deleteRoofProp(veh) end
    DroneDock.clear()
    for veh in pairs(consoleAdded) do
        if consoleThing then pcall(consoleThing.remove, consoleThing, veh) end
        consoleAdded[veh] = nil
    end
    destroyMonitorDui()
end)
