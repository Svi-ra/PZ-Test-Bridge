-- Test Bridge: game control for automated tests (README.md). Development only: nothing here runs unless called,
-- through the command file (<Zomboid>/testbridge/command.txt: "lua return TB.pos()") or the game's debug console.
--
--   Player   TB.pos()  TB.tp(x, y [, z])  TB.walk(x, y [, z])  TB.stop()  TB.face(x, y)  TB.safe(on)  TB.speed(n)
--   Camera   TB.cam(dx, dy)  TB.zoom(z)  (also the "cam" / "zoom" commands); TB.screen(x, y [, z]) -> window pixel
--   UI       TB.ui([filter])  TB.click(target)  TB.text(target, s)  TB.close(target)  TB.shot(name)
--   Menus    TB.rmenu(x, y [, z]) opens a square's context menu; TB.option(text) picks an option
--   State    TB.state()  -> "mainmenu" | "ingame" | ...; TB.continue() loads the latest save from the main menu
--   World    TB.newworld(name, spec) creates a save from the main menu; TB.sandbox(spec) reads or sets sandbox options;
--            TB.weather(spec)  TB.season(name [, progress])
--   Around   TB.count(pattern [, radius]) objects by sprite name;  TB.trees([radius]) the densest grove
--
-- UI targets are an id from the last TB.ui() listing ("4.2.1"), or text matched case-insensitively against an
-- element's title / name / text (first visible match, deepest first). All functions return a string for the log.

TB = TB or {}

local function player() return getSpecificPlayer(0) end

local function fmt(v) return string.format("%.2f", v) end

-- ---------------------------------------------------------------- player

function TB.pos()
    local p = player()
    if not p then return "no player" end
    return "x=" .. fmt(p:getX()) .. " y=" .. fmt(p:getY()) .. " z=" .. fmt(p:getZ()) .. " dir=" .. tostring(p:getDir())
            .. " moving=" .. tostring(p:isPlayerMoving())
end

function TB.tp(x, y, z)
    local p = player()
    if not p then return "no player" end
    p:teleportTo(x, y, z or math.floor(p:getZ()))
    return "teleported: " .. TB.pos()
end

function TB.walk(x, y, z)
    local p = player()
    if not p then return "no player" end
    local sq = getCell():getGridSquare(x, y, z or math.floor(p:getZ()))
    if not sq then return "square not loaded" end
    ISTimedActionQueue.clear(p)
    ISTimedActionQueue.add(ISWalkToTimedAction:new(p, sq))
    return "walking to " .. x .. "," .. y
end

function TB.stop()
    local p = player()
    if not p then return "no player" end
    ISTimedActionQueue.clear(p)
    p:getPathFindBehavior2():cancel()
    return "stopped"
end

function TB.face(x, y)
    local p = player()
    if not p then return "no player" end
    p:faceLocation(x, y)
    return "facing " .. x .. "," .. y
end

-- Test safety on the dev save: zombies ignore and cannot hurt the player.
function TB.safe(on)
    local p = player()
    if not p then return "no player" end
    on = on ~= false
    p:setGodMod(on)
    p:setInvisible(on)
    p:setGhostMode(on)
    return "safe=" .. tostring(on)
end

-- Game speed: 0 pause, 1 normal, 2-4 fast forward (as the speed buttons).
function TB.speed(n)
    setGameSpeed(n)
    return "speed=" .. tostring(n) .. " paused=" .. tostring(isGamePaused())
end

-- Screen pixel (window coordinates, UI scale) of a world point, for clicks through real input.
function TB.screen(x, y, z)
    local p = player()
    z = z or (p and math.floor(p:getZ())) or 0
    local sx = isoToScreenX(0, x, y, z)
    local sy = isoToScreenY(0, x, y, z)
    return "screen x=" .. math.floor(sx) .. " y=" .. math.floor(sy)
end

-- ---------------------------------------------------------------- camera (Java side: Bridge.cam / zoom / time)

-- the Java side answers "ok: ..." like every command; the lua command adds its own "ok:", so drop this one
local function bridge(line) return (string.gsub(TestBridge_command(line), "^ok: ", "")) end
function TB.cam(dx, dy) return bridge("cam " .. (dx or 0) .. " " .. (dy or 0)) end
function TB.zoom(z) return bridge(z and ("zoom " .. z) or "zoom") end
function TB.time(hour) return bridge(hour and ("time " .. hour) or "time") end

-- ---------------------------------------------------------------- UI

local last = {}   -- id -> element table, from the last TB.ui()

local function textOf(t)
    for _, k in ipairs({ "title", "name", "text", "label", "internal" }) do
        local v = t[k]
        if type(v) == "string" and v ~= "" then return v end
    end
    if t.javaObject and t.Type == "ISTextEntryBox" then return t:getText() end
    return ""
end

local function visible(t)
    return t.javaObject and t.javaObject:isReallyVisible()
end

local function childrenOf(t)
    local list = {}
    if t.children then
        for _, c in pairs(t.children) do table.insert(list, c) end
        table.sort(list, function(a, b) return (a.ID or 0) < (b.ID or 0) end)
    end
    return list
end

local function walk(t, id, depth, fn)
    fn(t, id, depth)
    for i, c in ipairs(childrenOf(t)) do walk(c, id .. "." .. i, depth + 1, fn) end
end

local function roots()
    local out = {}
    local ui = UIManager.getUI()
    for i = 0, ui:size() - 1 do
        local t = ui:get(i):getTable()
        if t then table.insert(out, t) end
    end
    return out
end

-- Lists visible UI elements: "id Type 'text' x,y wxh" (absolute window pixels), context menu options as "id/opt N".
-- filter: only lines containing it (case-insensitive). The listing also defines the ids TB.click() accepts.
function TB.ui(filter)
    last = {}
    local lines = {}
    filter = filter and string.lower(filter)
    for i, r in ipairs(roots()) do
        walk(r, tostring(i), 0, function(t, id, depth)
            if not visible(t) then return end
            last[id] = t
            local line = string.rep("  ", depth) .. id .. " " .. tostring(t.Type) .. " '" .. textOf(t) .. "' "
                    .. math.floor(t:getAbsoluteX()) .. "," .. math.floor(t:getAbsoluteY()) .. " "
                    .. math.floor(t:getWidth()) .. "x" .. math.floor(t:getHeight())
            if t.Type == "ISContextMenu" and t.options then
                for n = 1, t.numOptions - 1 do
                    local o = t.options[n]
                    if o then line = line .. "\n" .. string.rep("  ", depth + 1) .. id .. "/opt " .. n .. " '" .. tostring(o.name) .. "'"
                            .. ((o.notAvailable or o.isDisabled) and " (disabled)" or "") end
                end
            end
            if not filter or string.find(string.lower(line), filter, 1, true) then table.insert(lines, line) end
        end)
    end
    return "ui " .. #lines .. " elements\n" .. table.concat(lines, "\n")
end

local function find(target)
    if last[target] and visible(last[target]) then return last[target], target end
    local want = string.lower(tostring(target))
    local best, bestId, bestDepth = nil, nil, -1
    for i, r in ipairs(roots()) do
        walk(r, tostring(i), 0, function(t, id, depth)
            if visible(t) and depth > bestDepth and string.find(string.lower(textOf(t)), want, 1, true) then
                best, bestId, bestDepth = t, id, depth
            end
        end)
    end
    return best, bestId
end

-- Clicks a UI element the way its own handlers expect: ISButton:forceClick, else onMouseDown + onMouseUp at its
-- centre (main menu labels, list items, tick boxes). Returns its centre too, for a real click if this is not enough.
function TB.click(target)
    local t, id = find(target)
    if not t then return "no visible element matching '" .. tostring(target) .. "'" end
    local w, h = t:getWidth(), t:getHeight()
    local how
    if t.forceClick then
        t:forceClick()
        how = "forceClick"
    else
        if t.onMouseDown then t:onMouseDown(w / 2, h / 2) end
        if t.onMouseUp then t:onMouseUp(w / 2, h / 2) end
        how = "mouseDown/Up"
    end
    return "clicked " .. id .. " " .. tostring(t.Type) .. " '" .. textOf(t) .. "' (" .. how .. ") centre "
            .. math.floor(t:getAbsoluteX() + w / 2) .. "," .. math.floor(t:getAbsoluteY() + h / 2)
end

function TB.text(target, s)
    local t, id = find(target)
    if not t or not t.setText then return "no text box matching '" .. tostring(target) .. "'" end
    t:setText(s)
    if t.onTextChange then pcall(t.onTextChange, t.target or t, t) end
    return "text " .. id .. " = '" .. s .. "'"
end

-- Selects an option of the open context menu(s) by text, as its onMouseUp does.
function TB.option(text)
    local want = string.lower(text)
    for _, r in ipairs(roots()) do
        local found
        walk(r, "", 0, function(t)
            if not found and visible(t) and t.Type == "ISContextMenu" and t.options then
                for n = 1, t.numOptions - 1 do
                    local o = t.options[n]
                    if o and o.name and string.find(string.lower(o.name), want, 1, true) then found = { t, o } break end
                end
            end
        end)
        if found then
            local menu, o = found[1], found[2]
            if o.subOption then return "'" .. o.name .. "' opens a submenu: TB.ui('ISContextMenu') after hovering it" end
            if not o.onSelect or o.notAvailable or o.isDisabled then return "'" .. o.name .. "' is not available" end
            ISContextMenu.globalPlayerContext = menu.player
            menu:closeAll()
            o.onSelect(o.target, o.param1, o.param2, o.param3, o.param4, o.param5, o.param6, o.param7, o.param8, o.param9, o.param10)
            return "selected '" .. o.name .. "'"
        end
    end
    return "no context menu option matching '" .. text .. "'"
end

-- Opens the world context menu of a square, as a right-click there does (ISObjectClickHandler path). Real right-clicks
-- through SendInput are too short for the game to see; use this, then TB.ui('ISContextMenu') and TB.option(text).
function TB.rmenu(x, y, z)
    local p = player()
    if not p then return "no player" end
    z = z or math.floor(p:getZ())
    local sq = getCell():getGridSquare(x, y, z)
    if not sq then return "square not loaded" end
    local objects = {}
    local list = sq:getObjects()
    for i = 0, list:size() - 1 do table.insert(objects, list:get(i)) end
    if #objects == 0 then return "no objects on " .. x .. "," .. y end
    local sx = isoToScreenX(0, x + 0.5, y + 0.5, z)
    local sy = isoToScreenY(0, x + 0.5, y + 0.5, z)
    ISContextManager.getInstance().createWorldMenu(0, objects[#objects], objects, sx, sy)
    return "menu for " .. x .. "," .. y .. " (" .. #objects .. " objects) at " .. math.floor(sx) .. "," .. math.floor(sy)
end

function TB.close(target)
    local t, id = find(target)
    if not t then return "no visible element matching '" .. tostring(target) .. "'" end
    if t.close then t:close() else t:setVisible(false) end
    return "closed " .. id
end

-- Full frame with UI (front buffer, as vanilla's screenshot key) to <Zomboid>/Screenshots/<name>.png; written on the
-- render thread a frame later.
function TB.shot(name)
    name = (name or "pl") .. ".png"
    takeScreenshot(name)
    return "screenshot " .. name .. " " .. getCore():getScreenWidth() .. "x" .. getCore():getScreenHeight()
end

-- ---------------------------------------------------------------- state

function TB.state()
    local s = "unknown"
    if MainScreen and MainScreen.instance and MainScreen.instance:isReallyVisible() and not MainScreen.instance.inGame then
        s = "mainmenu"
    elseif player() then
        s = "ingame" .. (isGamePaused() and " paused" or "")
        if MainScreen and MainScreen.instance and MainScreen.instance:isReallyVisible() then s = s .. " escmenu" end
    end
    return s .. " screen=" .. getCore():getScreenWidth() .. "x" .. getCore():getScreenHeight()
            .. " mouse=" .. getMouseX() .. "," .. getMouseY()
end

function TB.continue()
    if not (MainScreen and MainScreen.latestSaveWorld) then return "no latest save" end
    MainScreen.continueLatestSave(MainScreen.latestSaveGameMode, MainScreen.latestSaveWorld)
    return "loading " .. tostring(MainScreen.latestSaveGameMode) .. "/" .. tostring(MainScreen.latestSaveWorld)
end

-- ---------------------------------------------------------------- world, weather, season

-- "a=1 b=true c=text" -> pairs in order, values as number / boolean / string
local function pairsOf(spec)
    local out = {}
    for k, v in string.gmatch(tostring(spec or ""), "([%w_%.]+)=([^%s]+)") do
        local value = v
        if v == "true" then value = true elseif v == "false" then value = false elseif tonumber(v) then value = tonumber(v) end
        table.insert(out, { key = k, value = value })
    end
    return out
end

local function setOptions(list)
    local options, out = getSandboxOptions(), {}
    for _, e in ipairs(list) do
        local option = options:getOptionByName(e.key)
        if not option then return nil, "no sandbox option '" .. e.key .. "'" end
        options:set(e.key, e.value)
        table.insert(out, e.key .. "=" .. tostring(option:getValue()))
    end
    options:toLua()
    return table.concat(out, " ")
end

-- Sandbox options: TB.sandbox("Zombies=6 MyMod.Option=true") sets them (in game: at once, but a mod may read them only
-- at start-up); TB.sandbox("MyMod") lists the options whose name contains the text.
function TB.sandbox(spec)
    local list = pairsOf(spec)
    if #list > 0 then
        local done, err = setOptions(list)
        return done or ("ERROR " .. err)
    end
    local options, out = getSandboxOptions(), {}
    local filter = string.lower(tostring(spec or ""))
    for i = 0, options:getNumOptions() - 1 do
        local o = options:getOptionByIndex(i)
        if string.find(string.lower(o:getName()), filter, 1, true) then
            table.insert(out, o:getName() .. "=" .. tostring(o:getValue()))
        end
    end
    return #out == 0 and "no option matches" or table.concat(out, " ")
end

-- Main menu -> new save, through the menu's own handlers, in one frame. spec: "mode=Apocalypse region=Muldraugh" and
-- any sandbox options ("StartMonth=10 Zombies=6"). The mods are those of the main menu. Loading starts at once.
function TB.newworld(name, spec)
    local main = MainScreen and MainScreen.instance
    if not main or main.inGame then return "ERROR not on the main menu" end
    if not name or name ~= sanitizeWorldName(name) then return "ERROR bad save name" end
    local mode, region, options = "Apocalypse", nil, {}
    for _, e in ipairs(pairsOf(spec)) do
        if e.key == "mode" then mode = e.value elseif e.key == "region" then region = string.lower(e.value)
        else table.insert(options, e) end
    end
    if checkSaveFolderExists(mode .. getFileSeparator() .. name) then return "ERROR save exists: " .. mode .. "/" .. name end
    for _, e in ipairs(options) do -- before the first screen changes
        if not getSandboxOptions():getOptionByName(e.key) then return "ERROR no sandbox option '" .. e.key .. "'" end
    end
    local screen, panel = main.soloScreen, nil
    for _, p in ipairs(screen.panels) do if p.data and p.data.mode == mode then panel = p end end
    if not panel or mode == GameMode.SANDBOX:toString() or mode == GameMode.CHALLENGES:toString() then
        return "ERROR mode must be Apocalypse, Outbreak, Rising or Extinction"
    end
    -- the menu's SOLO entry does this; without it the save gets an empty mods.txt and CONTINUE opens it without mods
    ActiveMods.getById("currentGame"):copyFrom(ActiveMods.getById("default"))
    main.bottomPanel:setVisible(false)
    screen:onItemClick(panel, 0, 0)
    screen:clickPlay()
    local map = MapSpawnSelect.instance
    if not map:isVisible() then return "ERROR the spawn screen did not open (a map mod's world choice?)" end
    if region then
        local found
        for i, it in ipairs(map.listbox.items) do
            if it.item.region and string.find(string.lower(it.item.name), region, 1, true) then found = found or i end
        end
        if not found then return "ERROR no spawn region '" .. region .. "'" end
        map.listbox.selected = found
    end
    map.textEntry:setText(name)
    map:onOptionMouseDown({ internal = "NEXT" }, 0, 0)
    local set, err = setOptions(options)
    if not set then return "ERROR " .. err end
    main.charCreationProfession:onOptionMouseDown({ internal = "NEXT" }, 0, 0)
    main.charCreationMain:onOptionMouseDown({ internal = "NEXT" }, 0, 0)
    return "creating " .. mode .. "/" .. name .. " in " .. tostring(map.selectedRegion.name) .. " " .. set
end

local CLIMATE = { rain = 3, temp = 4, fog = 5, wind = 6, cloud = 8 }

-- Weather through the climate's admin values, so the game and every mod see it. spec: "wind=0.6 rain=0.7 cloud=0.8 fog=0
-- temp=-12 snow=true snowcover=true" (0..1, degrees C; snow = precipitation falls as snow, snowcover = 70 % on the
-- ground at the next climate update). TB.weather("off") gives the weather back; TB.weather() shows it. Not saved.
function TB.weather(spec)
    local c = getClimateManager()
    if not player() then return "no player" end
    if spec == "off" then
        for _, id in pairs(CLIMATE) do c:getClimateFloat(id):setEnableAdmin(false) end
        c:getClimateBool(0):setEnableAdmin(false)
        getCore():setForceSnow(false)
        return "weather released"
    end
    local set = {}
    for _, e in ipairs(pairsOf(spec)) do
        if CLIMATE[e.key] and type(e.value) == "number" then
            local f = c:getClimateFloat(CLIMATE[e.key])
            f:setEnableAdmin(true)
            f:setAdminValue(e.value)
        elseif e.key == "snow" and type(e.value) == "boolean" then
            c:getClimateBool(0):setEnableAdmin(true)
            c:getClimateBool(0):setAdminValue(e.value)
        elseif e.key == "snowcover" and type(e.value) == "boolean" then
            getCore():setForceSnow(e.value)
        else
            return "ERROR unknown or wrong value: " .. e.key .. "=" .. tostring(e.value)
        end
        table.insert(set, e.key .. "=" .. tostring(e.value))
    end
    if #set > 0 then return "set " .. table.concat(set, " ") end
    local out = {}
    for k, id in pairs(CLIMATE) do table.insert(out, k .. "=" .. fmt(c:getClimateFloat(id):getFinalValue())) end
    table.sort(out)
    return table.concat(out, " ") .. " snow=" .. tostring(c:getPrecipitationIsSnow()) .. " ground=" .. getCell():getSnowTarget() .. "%"
end

local SEASONS = { spring = 1, summer = 2, autumn = 4, winter = 5 }

local function seasonState()
    local s, g = getErosion():getSeasons(), getGameTime()
    local id, name = s:getSeason(), "?"
    for k, v in pairs(SEASONS) do if v == id then name = k end end
    return name .. " (" .. id .. ") day " .. fmt(s:getSeasonDay()) .. "/" .. fmt(s:getSeasonDays()) .. " date "
            .. (g:getDay() + 1) .. "." .. (g:getMonth() + 1) .. "." .. g:getYear()
end

-- TB.season("autumn", 0.5): moves the game DATE to that point of the season (this year's; the clock, the world's age
-- and what depends on it stay). Changes the save. A mod with a season clock of its own may write its season back:
-- Atmospherics does, so its own test override is used when it is there. TB.season() shows the season.
function TB.season(name, progress)
    if not player() then return "no player" end
    if not name then return seasonState() end
    local id = SEASONS[name]
    if not id then return "ERROR season must be spring, summer, autumn or winter" end
    if AtmosphericsSeasonDebug and AtmosphericsSeasonDebug.select then
        return "Atmospherics override=" .. tostring(AtmosphericsSeasonDebug.select(id)) .. " (middle of the season, until reload) " .. seasonState()
    end
    local want, g = progress or 0.5, getGameTime()
    local probe, best, score = getErosion():getSeasons():clone(), nil, nil
    for month = 0, 11 do for day = 0, 27 do
        probe:setDay(day, month, g:getYear())
        if probe:getSeason() == id then
            local d = math.abs(probe:getSeasonProgression() - want)
            if not score or d < score then best, score = { day, month }, d end
        end
    end end
    if not best then return "ERROR no such season in this climate" end
    g:setDay(best[1])
    g:setMonth(best[2])
    getErosion():mainTimer()          -- sees the new date: season, next epoch (ErosionMain.java:95-131)
    getErosion():DebugUpdateMapNow()  -- repaints trees and plants of the loaded chunks (vanilla in debug mode, each day)
    getClimateManager():forceDayInfoUpdate()
    return seasonState()
end

-- ---------------------------------------------------------------- around the player

-- Objects (and their attached sprites) whose sprite name contains the text, within radius squares on the player's level.
function TB.count(pattern, radius)
    local p = player()
    if not p then return "no player" end
    radius = radius or 25
    local px, py, z = math.floor(p:getX()), math.floor(p:getY()), math.floor(p:getZ())
    local objects, attached, squares, names = 0, 0, 0, {}
    for x = px - radius, px + radius do for y = py - radius, py + radius do
        local sq = getSquare(x, y, z)
        if sq then
            squares = squares + 1
            local list = sq:getObjects()
            for i = 0, list:size() - 1 do
                local o = list:get(i)
                local n = o:getSprite() and o:getSprite():getName()
                if n and string.find(n, pattern, 1, true) then objects = objects + 1; names[n] = (names[n] or 0) + 1 end
                local att = o:getAttachedAnimSprite()
                if att then for k = 0, att:size() - 1 do
                    local s = att:get(k):getParentSprite()
                    local an = s and s:getName()
                    if an and string.find(an, pattern, 1, true) then attached = attached + 1; names[an] = (names[an] or 0) + 1 end
                end end
            end
        end
    end end
    local top = {}
    for n, c in pairs(names) do table.insert(top, { n, c }) end
    table.sort(top, function(a, b) return a[2] > b[2] end)
    local out = {}
    for i = 1, math.min(8, #top) do table.insert(out, top[i][1] .. " x" .. top[i][2]) end
    return "objects=" .. objects .. " attached=" .. attached .. " squares=" .. squares .. " " .. table.concat(out, ", ")
end

-- The 16x16 block with the most trees within radius squares: a place to TB.tp to.
function TB.trees(radius)
    local p = player()
    if not p then return "no player" end
    radius = radius or 60
    local px, py = math.floor(p:getX()), math.floor(p:getY())
    local blocks, total, best = {}, 0, nil
    for x = px - radius, px + radius do for y = py - radius, py + radius do
        local sq = getSquare(x, y, 0)
        if sq and sq:getTree() then
            total = total + 1
            local bx, by = math.floor(x / 16), math.floor(y / 16)
            local key = bx .. "," .. by
            local b = blocks[key] or { n = 0, x = bx * 16 + 8, y = by * 16 + 8 }
            b.n = b.n + 1
            blocks[key] = b
            if not best or b.n > best.n then best = b end
        end
    end end
    if not best then return "no trees within " .. radius end
    return "trees=" .. total .. " best=" .. best.n .. " at " .. best.x .. "," .. best.y
end

-- The command file is polled from here, every frame, in game and on the main menu. Remove first, so reloading this
-- file with "luafile" does not add a second handler.
if TB.onPostUIDraw then Events.OnPostUIDraw.Remove(TB.onPostUIDraw) end
function TB.onPostUIDraw()
    if TestBridge_tick then TestBridge_tick() end
end
Events.OnPostUIDraw.Add(TB.onPostUIDraw)

return TB
