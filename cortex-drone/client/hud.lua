DroneHud = {}
local H = DroneHud
local SendNUIMessage = SendNUIMessage
local SendNuiMessage = SendNuiMessage
local floor, concat, tostring = math.floor, table.concat, tostring
local ready, open, opening, legend = false, false, nil, 0
local sentFull = false
local prev = {}
local delta = {}
local jParts = {}
local envelope = { action = 'drone:state', data = delta }

local function send(action, data)
    if ready then SendNUIMessage({ action = action, data = data }) end
end

local function clearPrev()
    sentFull = false
    for k in pairs(prev) do prev[k] = nil end
end

local function samePlace(a, b)
    if a == b then return true end
    if not a or not b then return false end
    return a.street == b.street and a.area == b.area
end

local function sameTarget(a, b)
    if a == b then return true end
    if not a or not b then return false end
    return a.kind == b.kind and a.title == b.title and a.plate == b.plate and a.owner == b.owner
        and a.detail == b.detail and a.hidden == b.hidden
        and floor((a.speed or 0) * 2 + 0.5) == floor((b.speed or 0) * 2 + 0.5)
        and floor((a.range or 0) * 10 + 0.5) == floor((b.range or 0) * 10 + 0.5)
end

local function samePayload(a, b)
    if a == b then return true end
    if not a or not b then return false end
    return a.kind == b.kind and a.count == b.count and a.ready == b.ready and a.armed == b.armed
end

local function sameWarning(a, b)
    if a == b then return true end
    if not a or not b then return false end
    return a.code == b.code and a.severity == b.severity
end

local function sameCine(a, b)
    if a == b then return true end
    if not a or not b then return false end
    return a.shot == b.shot and a.self == b.self and a.frame == b.frame and a.toast == b.toast
end

function H.open(data)
    opening, open = data, true
    clearPrev()
    send('drone:open', data)
end

local deltaKeys = {}
local deltaN = 0

local function diffNum(key, val)
    if prev[key] == val then return end
    prev[key] = val
    deltaN = deltaN + 1
    deltaKeys[deltaN] = key
    jParts[deltaN] = val and (',"' .. key .. '":' .. tostring(val)) or (',"' .. key .. '":false')
end

local function diffStr(key, val)
    if prev[key] == val then return end
    prev[key] = val
    deltaN = deltaN + 1
    deltaKeys[deltaN] = key
    jParts[deltaN] = val and (',"' .. key .. '":"' .. val .. '"') or (',"' .. key .. '":false')
end

local function diffBool(key, val)
    if prev[key] == val then return end
    prev[key] = val
    deltaN = deltaN + 1
    deltaKeys[deltaN] = key
    jParts[deltaN] = val and (',"' .. key .. '":true') or (',"' .. key .. '":false')
end

function H.state(state)
    if not open or not ready then return end
    if not sentFull then
        sentFull = true
        prev.mode = state.mode
        prev.boost = state.boost == true
        prev.status = state.status
        prev.battery = floor(state.battery + 0.5)
        local rem = state.remaining
        prev.remaining = rem >= 60 and (floor(rem * 0.2 + 0.5) * 5) or floor(rem + 0.5)
        prev.signal = state.signal
        prev.heading = floor(state.heading * 2 + 0.5) * 0.5
        prev.home = state.home and floor(state.home + 0.5) or false
        prev.altitude = floor(state.altitude * 3 + 0.5) / 3
        prev.distance = floor(state.distance * 3 + 0.5) / 3
        prev.hspeed = floor(state.hspeed * 10 + 0.5) * 0.1
        prev.vspeed = floor(state.vspeed * 10 + 0.5) * 0.1
        prev.throttle = state.throttle or false
        prev.gimbal = floor(state.gimbal * 2 + 0.5) * 0.5
        prev.zoom = floor(state.zoom * 10 + 0.5) * 0.1
        prev.vision = state.vision
        prev.view = state.view
        prev.light = state.light == true
        prev.lightPitch = floor(state.lightPitch * 2 + 0.5) * 0.5
        prev.range = state.range and (floor(state.range * 10 + 0.5) * 0.1) or false
        prev.trip = state.trip and floor(state.trip + 0.5) or false
        prev.reserve = state.reserve and floor(state.reserve + 0.5) or false
        prev.ahead = state.ahead and (floor(state.ahead * 10 + 0.5) * 0.1) or false
        prev.place = state.place or false
        prev.lock = state.lock or false
        prev.target = state.target or false
        prev.payload = state.payload or false
        prev.warning = state.warning or false
        prev.cine = state.cine or false
        send('drone:state', state)
        return
    end
    deltaN = 0
    local v
    v = state.mode
    if prev.mode ~= v then diffStr('mode', v) end
    v = state.boost == true
    if prev.boost ~= v then diffBool('boost', v) end
    v = state.status
    if prev.status ~= v then diffStr('status', v) end
    v = floor(state.battery + 0.5)
    if prev.battery ~= v then diffNum('battery', v) end
    local rem = state.remaining
    v = rem >= 60 and (floor(rem * 0.2 + 0.5) * 5) or floor(rem + 0.5)
    if prev.remaining ~= v then diffNum('remaining', v) end
    v = state.signal
    if prev.signal ~= v then diffNum('signal', v) end
    v = floor(state.heading * 2 + 0.5) * 0.5
    if prev.heading ~= v then diffNum('heading', v) end
    v = state.home and floor(state.home + 0.5) or false
    if prev.home ~= v then diffNum('home', v) end
    v = floor(state.altitude * 3 + 0.5) / 3
    if prev.altitude ~= v then diffNum('altitude', v) end
    v = floor(state.distance * 3 + 0.5) / 3
    if prev.distance ~= v then diffNum('distance', v) end
    v = floor(state.hspeed * 10 + 0.5) * 0.1
    if prev.hspeed ~= v then diffNum('hspeed', v) end
    v = floor(state.vspeed * 10 + 0.5) * 0.1
    if prev.vspeed ~= v then diffNum('vspeed', v) end
    v = state.throttle or false
    if prev.throttle ~= v then diffNum('throttle', v) end
    v = floor(state.gimbal * 2 + 0.5) * 0.5
    if prev.gimbal ~= v then diffNum('gimbal', v) end
    v = floor(state.zoom * 10 + 0.5) * 0.1
    if prev.zoom ~= v then diffNum('zoom', v) end
    v = state.vision
    if prev.vision ~= v then diffStr('vision', v) end
    v = state.view
    if prev.view ~= v then diffStr('view', v) end
    v = state.light == true
    if prev.light ~= v then diffBool('light', v) end
    v = floor(state.lightPitch * 2 + 0.5) * 0.5
    if prev.lightPitch ~= v then diffNum('lightPitch', v) end
    v = state.range and (floor(state.range * 10 + 0.5) * 0.1) or false
    if prev.range ~= v then diffNum('range', v) end
    v = state.trip and floor(state.trip + 0.5) or false
    if prev.trip ~= v then diffNum('trip', v) end
    v = state.reserve and floor(state.reserve + 0.5) or false
    if prev.reserve ~= v then diffNum('reserve', v) end
    v = state.ahead and (floor(state.ahead * 10 + 0.5) * 0.1) or false
    if prev.ahead ~= v then diffNum('ahead', v) end
    v = state.lock or false
    if prev.lock ~= v then diffStr('lock', v) end

    local cPlace = (prev.place or nil) ~= state.place and not samePlace(prev.place or nil, state.place)
    local cTarget = (prev.target or nil) ~= state.target and not sameTarget(prev.target or nil, state.target)
    local cPayload = (prev.payload or nil) ~= state.payload and not samePayload(prev.payload or nil, state.payload)
    local cWarn = (prev.warning or nil) ~= state.warning and not sameWarning(prev.warning or nil, state.warning)
    local cCine = (prev.cine or nil) ~= state.cine and not sameCine(prev.cine or nil, state.cine)

    if deltaN == 0 and not (cPlace or cTarget or cPayload or cWarn or cCine) then return end
    if not (cPlace or cTarget or cPayload or cWarn or cCine) and SendNuiMessage then
        SendNuiMessage('{"action":"drone:state","data":{"delta":true' .. concat(jParts, '', 1, deltaN) .. '}}')
        return
    end
    for k in pairs(delta) do delta[k] = nil end
    for i = 1, deltaN do
        local k = deltaKeys[i]
        delta[k] = prev[k]
    end
    if cPlace then prev.place = state.place or false; delta.place = prev.place end
    if cTarget then prev.target = state.target or false; delta.target = prev.target end
    if cPayload then prev.payload = state.payload or false; delta.payload = prev.payload end
    if cWarn then prev.warning = state.warning or false; delta.warning = prev.warning end
    if cCine then prev.cine = state.cine or false; delta.cine = prev.cine end
    delta.delta = true
    SendNUIMessage(envelope)
end

function H.legend(px)
    px = floor((tonumber(px) or 0) + 0.5)
    if px == legend then return end
    legend = px
    send('drone:legend', px)
end

function H.close()
    if not open then return end
    open, opening = false, nil
    clearPrev()
    H.legend(0)
    send('drone:close', {})
end

RegisterNUICallback('ready', function(_, cb)
    ready = true
    cb({ ok = true })
    if open and opening then
        clearPrev()
        send('drone:open', opening)
        send('drone:legend', legend)
    end
end)
