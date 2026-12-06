-- Route mode: given two entrance regions, find a path between them through the current
-- (possibly shuffled) graph and display each hop on the Route tab.
-- Ported/trimmed from the ALTTP AP pack (scripts/logic/logic_main.lua GetRoute/FindPath),
-- using the category-gated entrance detour (EntranceDetourTarget) instead of side matching.
--
-- Loaded after canreach.lua and entrance_item.lua. GetRoute is called from an EntranceItem's
-- middle-click (route mode). The Route tab shows solidblack0..N tiles (items/route.json).

ROUTE_TILE_COUNT = 30

-- saved last warp taken (from a bounce)
LAST_WARP_TOKEN = nil
-- region the last bounce put the player in outright (dig/escape rope arrival)
LAST_WARP_REGION = nil
-- fly token (or HOME_SENTINEL) the last bounce landed on; resolved lazily in
-- CurrentRegionNode, like the ER pairing, so a reroute or a reconnect isn't baked in
LAST_WARP_SPAWN = nil

-- wLastWarpID id ranges, from the apworld's data/warp_ids.json.
local SPAWN_ID_BASE = 0x2000
local DIG_ID_BASE = 0x4000
local SPAWN_HOME = 23
local HOME_SENTINEL = "@HOME"

-- Route blink: the route's entrance sections alternate Gold/Red once per second until the
-- final entrance is traversed or ROUTE_BLINK_SECONDS pass.
local ROUTE_BLINK_SECONDS = 300
local ROUTE_BLINK_HANDLER = "route blink handler"
local BLINK_SECTIONS = {}
local BLINK_ITEMS = {}
local BLINK_FINAL_TOKEN = nil
local BLINK_ELAPSED = 0
local BLINK_TICK = 0
local BLINK_GOLD = true

-- The player can always warp back to their starting town, so route mode treats "warp home"
-- as a virtual one-hop transition available on every node. HOME is the active start-town
-- region node (set per route in GetRoute); nil until then. See HomeRegion below.
local HOME = nil

local FLY_HOPS = {}

local RED_WARP_EXIT
for _, exit in pairs(REGION_SILVER_CAVE_ROOM_3.exits) do
    if exit[1] == REGION_SILVER_CAVE_OUTSIDE then
        RED_WARP_EXIT = exit
    end
end

local KANTO_DARK_AREAS = { diglettscave = true, mountmoon = true, rocktunnel = true }

--- The dark-area nodes the player can't light right now, whatever the Flash/dark settings.
---@return table<table, boolean>
local function UnlitDarkNodes()
    local lit = { johto = can_use_flash("johto"), kanto = can_use_flash("kanto") }
    local nodes = {}
    for area, regions in pairs(DARK_AREA_REGIONS) do
        if not lit[KANTO_DARK_AREAS[area] and "kanto" or "johto"] then
            for _, name in ipairs(regions) do
                nodes[NAMED_NODES[name]] = true
            end
        end
    end
    return nodes
end

--- The starting-town region for this seed: the single Entry_point exit whose start_town_*
--- rule currently passes. Derived from the structural entry edges in connections.lua so there
--- is one source of truth. Returns nil if no start town is set yet.
---@return table|nil
local function HomeRegion()
    for _, exit in pairs(Entry_point.exits) do
        local ok = exit[2](0)
        if type(ok) == "boolean" then ok = A(ok) end
        if ok and ok > ACCESS_NONE then
            return exit[1]
        end
    end
    return nil
end

local function FlyHopLabel(token)
    return "Fly: " .. FlyRegionPrettyName(FLY_DESTINATIONS[token])
end

---@param level integer  the lowest access level a fly hop may have
local function ReachableFlyHops(level)
    local hops = {}
    for _, exit in pairs(Entry_point.exits) do
        local token = exit[7]
        if token then
            local ok = exit[2](0)
            if type(ok) == "boolean" then ok = A(ok) end
            local target = FlyDetourTarget(token)
            if ok and ok >= level
                and target:accessibility() > ACCESS_SEQUENCEBREAK - 1 then
                hops[#hops + 1] = { node = target, label = FlyHopLabel(token) }
            end
        end
    end
    return hops
end

--- Breadth-first search over the graph honoring the entrance detour. Every edge is one hop, so
--- the first time `finish` is reached is a fewest-hops route. Only steps onto nodes that are both
--- reachable (cached accessibility) and whose edge rule passes. The label of a hop is the
--- transition you physically traverse:
---   * walking edge      -> its inline pretty-name (exit[6])
---   * warp/entrance edge -> the door's pretty-name from ENTRANCE_REGISTRY[token] (exit[5]);
---     this is the door you step INTO, independent of where it currently leads once shuffled.
--- Structural/unnamed edges get "" and print nothing.
---@param start table
---@param finish table
---@param level integer  the lowest access level an edge may have
---@param avoid table<table, boolean>|nil  nodes the route may not pass through (finish excepted);
---       when given, the Beat Red warp is skipped too
---@return table[]|nil  the hops { label, token } from start to finish, or nil if unreachable
local function FindPath(start, finish, level, avoid)
    -- node -> { node = previous node, label, token } of the hop that first reached it
    local prev = { [start] = false }
    local queue = { start }
    local head = 1

    local function step(node, target, label, token)
        if avoid and avoid[target] and target ~= finish then
            return
        end
        if prev[target] == nil then
            prev[target] = { node = node, label = label or "", token = token }
            queue[#queue + 1] = target
        end
    end

    while queue[head] and prev[finish] == nil do
        local node = queue[head]
        head = head + 1
        for _, exit in pairs(node.exits) do
            local target = exit[1]
            local is_entrance = exit[3]
            if is_entrance and ER_CATEGORY_ENABLED[exit[4]] and not EntranceVanillaPinned(exit[5]) then
                target = EntranceDetourTarget(exit[5])
            elseif exit[7] then
                target = FlyDetourTarget(exit[7])
            end
            if prev[target] == nil and not (avoid and exit == RED_WARP_EXIT)
                and target:accessibility() > ACCESS_SEQUENCEBREAK - 1 then
                local access = exit[2](target.keys)
                if type(access) == "boolean" then
                    access = A(access)
                end
                if access >= level then
                    if is_entrance then
                        local row = ENTRANCE_REGISTRY[exit[5]]
                        step(node, target, row and row.pretty, exit[5])
                    elseif exit[7] then
                        step(node, target, FlyHopLabel(exit[7]))
                    else
                        step(node, target, exit[6])
                    end
                end
            end
        end

        -- Warp home: a virtual one-hop transition available from any node. Home is always
        -- reachable, so no rule/accessibility gate is needed. This lets the search pick
        -- "warp home, then walk out" when that is fewer hops than walking from here.
        if HOME then
            step(node, HOME, "Warp Home")
        end

        for _, hop in pairs(FLY_HOPS) do
            step(node, hop.node, hop.label)
        end
    end

    if prev[finish] == nil then
        return nil
    end
    local hops = {}
    local node = finish
    while prev[node] do
        table.insert(hops, 1, prev[node])
        node = prev[node].node
    end
    return hops
end

--- Clears all route tiles.
local function clearRouteTiles()
    for i = 0, ROUTE_TILE_COUNT do
        local tile = Tracker:FindObjectForCode("solidblack" .. tostring(i))
        if tile then
            tile.BadgeText = ""
        end
    end
end

--- Writes text onto a route tile with consistent styling.
local function writeRouteTile(index, text)
    local tile = Tracker:FindObjectForCode("solidblack" .. tostring(index))
    if not tile then
        return
    end
    tile.BadgeText = text
    tile:SetOverlayFontSize(16)
    tile.BadgeTextColor = "FFFFFFFF"
    tile:SetOverlayAlign("left")
end

--- The "Abort Routing" button at the top of the Routing tab: blank while no route is active.
RouteAbortItem = CustomItem:extend()

function RouteAbortItem:init()
    self:createItem("", {"route_abort"})
    self.ItemInstance.Icon = ImageReference:FromPackRelativePath("images/other/blank.png")
    self:show(false)
end

function RouteAbortItem:canProvideCode(code)
    return code == "route_abort"
end

function RouteAbortItem:show(active)
    local inst = self.ItemInstance
    inst.Name = active and "Abort Routing" or ""
    inst.BadgeText = active and "Abort Routing" or ""
    inst:SetOverlayFontSize(16)
    inst.BadgeTextColor = "#FFD700"
    inst:SetOverlayAlign("left")
end

function RouteAbortItem:onLeftClick()
    if BLINK_FINAL_TOKEN then
        StopRouting()
    end
end

ROUTE_ABORT_ITEM = RouteAbortItem()

local function setBlinkColor()
    local level = BLINK_GOLD and Highlight.Priority or Highlight.Avoid
    for _, section in ipairs(BLINK_SECTIONS) do
        section.Highlight = level
    end
end

--- Ends the active route: clears the blink highlights, lets the route's entrance squares read
--- as revealed again, empties the Route tiles and hides the abort button.
function StopRouting()
    ScriptHost:RemoveOnFrameHandler(ROUTE_BLINK_HANDLER)
    for _, section in ipairs(BLINK_SECTIONS) do
        section.Highlight = Highlight.None
    end
    for _, item in ipairs(BLINK_ITEMS) do
        item:setRouting(false)
    end
    BLINK_SECTIONS = {}
    BLINK_ITEMS = {}
    BLINK_FINAL_TOKEN = nil
    clearRouteTiles()
    ROUTE_ABORT_ITEM:show(false)
end

local function routeBlinkFrame(elapsed)
    BLINK_ELAPSED = BLINK_ELAPSED + elapsed
    if BLINK_ELAPSED >= ROUTE_BLINK_SECONDS then
        StopRouting()
        return
    end
    BLINK_TICK = BLINK_TICK + elapsed
    if BLINK_TICK >= 1 then
        BLINK_TICK = BLINK_TICK - 1
        BLINK_GOLD = not BLINK_GOLD
        setBlinkColor()
    end
end

--- Starts blinking the sections of the given entrance tokens (route order); the last one is
--- the entrance whose traversal ends the route.
---@param tokens string[]
local function startRouteBlink(tokens)
    if #tokens == 0 then
        return
    end
    for _, token in ipairs(tokens) do
        BLINK_SECTIONS[#BLINK_SECTIONS + 1] = Tracker:FindObjectForCode(ENTRANCE_REGISTRY[token].section)
        local item = ENTRANCE_ITEMS[token]
        if item then
            item:setRouting(true)
            BLINK_ITEMS[#BLINK_ITEMS + 1] = item
        end
    end
    BLINK_FINAL_TOKEN = tokens[#tokens]
    BLINK_ELAPSED = 0
    BLINK_TICK = 0
    BLINK_GOLD = true
    setBlinkColor()
    ROUTE_ABORT_ITEM:show(true)
    ScriptHost:AddOnFrameHandler(ROUTE_BLINK_HANDLER, routeBlinkFrame)
end

--- Compute and display the route from `start` to `finish` (both region Nodes) as the ordered
--- list of TRANSITIONS to traverse — one transition pretty-name per Route tile.
---@param start table
---@param finish table
---@param first_label string|nil  a hop written before the route (e.g. "Warp Home")
function GetRoute(start, finish, first_label)
    if start == nil or finish == nil then
        return
    end
    StopRouting()
    -- ensure the accessibility cache is current before pathfinding
    CanReach("Entry_point")

    HOME = HomeRegion()

    local avoid = UnlitDarkNodes()
    local hops
    for _, level in ipairs({ ACCESS_NORMAL, ACCESS_SEQUENCEBREAK }) do
        FLY_HOPS = ReachableFlyHops(level)
        hops = FindPath(start, finish, level, avoid) or FindPath(start, finish, level)
        if hops then
            break
        end
    end

    local route_tokens = {}
    if hops then
        local line = 0
        if first_label then
            writeRouteTile(line, first_label)
            line = line + 1
        end
        for _, hop in ipairs(hops) do
            if hop.label ~= "" then
                writeRouteTile(line, hop.label)
                line = line + 1
            end
            if hop.token then
                route_tokens[#route_tokens + 1] = hop.token
            end
        end
        if line == 0 then
            -- reachable, but no named transition lies between them (same area)
            writeRouteTile(0, "Already There")
        end
    else
        writeRouteTile(0, "No Route Found")
    end

    Tracker:UiHint("ActivateTab", "Routing")
    startRouteBlink(route_tokens)

    HOME = nil
    FLY_HOPS = {}
end

--- Records the warp id a map bounce carried. A map-connection crossing never commits a new
--- id, so the bounce omits the key entirely and the last position goes stale rather than nil.
---   0                  no warp identity (scripted warp, new game)
---   < SPAWN_ID_BASE    a warp that was traversed: the player is on its far side
---   SPAWN_ID_BASE + i  spawn point i -- fly/teleport (flypoints 0-22), Go Home (23);
---                      the pokecenter respawns above those are not mapped
---   DIG_ID_BASE + id   materialised standing ON warp id (dig, escape rope, warpback)
--- An id that resolves to nothing (0, a warp the registry doesn't own, an unmapped spawn)
--- is ignored: the last known position stands.
---@param id integer|nil
function SetLastWarp(id)
    if id == nil or id == 0 then
        return
    end
    local token, region, spawn
    if id >= DIG_ID_BASE then
        local row = ResolveEntranceRow(id - DIG_ID_BASE)
        -- standing on the tile rather than through it, so this is its near side
        region = row and EntranceSourceRegion(row.token) or nil
    elseif id >= SPAWN_ID_BASE then
        local index = id - SPAWN_ID_BASE
        if index == SPAWN_HOME then
            spawn = HOME_SENTINEL
        else
            spawn = FLY_REGION_TOKENS[index + 1]
        end
    else
        local row = ResolveEntranceRow(id)
        token = row and row.token or nil
    end
    if not (token or region or spawn) then
        return
    end
    if BLINK_FINAL_TOKEN and token == BLINK_FINAL_TOKEN and token ~= LAST_WARP_TOKEN then
        StopRouting()
        Tracker:UiHint("ActivateTab", "Overworld")
    end
    LAST_WARP_TOKEN = token
    LAST_WARP_REGION = region
    LAST_WARP_SPAWN = spawn
end

function CurrentRegionNode()
    local token = LAST_WARP_TOKEN
    if not token then
        local region = LAST_WARP_REGION
        if LAST_WARP_SPAWN == HOME_SENTINEL then
            return HomeRegion()
        elseif LAST_WARP_SPAWN then
            region = FLY_DESTINATIONS[LAST_WARP_SPAWN]
        end
        return region and NAMED_NODES[region] or nil
    end
    local cat = ENTRANCE_CATEGORY and ENTRANCE_CATEGORY[token]
    if cat and ER_CATEGORY_ENABLED and ER_CATEGORY_ENABLED[cat] then
        local target = EntranceDetourTarget(token)
        if target and target ~= Empty_node then
            return target
        end
    end
    return NAMED_NODES[EntranceDestRegion(token)]
end

--- Routes from the player's current position to `finish`; with the position unknown, the
--- route starts with a trip back to the starting town and goes on from there.
---@param finish table
function RouteFromCurrent(finish)
    local from = CurrentRegionNode()
    if from then
        GetRoute(from, finish)
    else
        GetRoute(HomeRegion(), finish, "Warp Home")
    end
end
