ScriptHost:LoadScript("scripts/autotracking/item_mapping.lua")
ScriptHost:LoadScript("scripts/autotracking/location_mapping.lua")
ScriptHost:LoadScript("scripts/autotracking/map_mapping.lua")
ScriptHost:LoadScript("scripts/autotracking/flag_mapping.lua")
ScriptHost:LoadScript("scripts/autotracking/sign_mapping.lua")
ScriptHost:LoadScript("scripts/autotracking/encounter_mapping.lua")
ScriptHost:LoadScript("scripts/autotracking/evolution_location_mapping.lua")
ScriptHost:LoadScript("scripts/autotracking/ap_helper.lua")
ScriptHost:LoadScript("scripts/autotracking/request_mapping.lua")

CUR_INDEX = -1
PLAYER_ID = -1
TEAM_NUMBER = 0

EVOLUTION_DATA = ""
BREEDING_DATA = ""
allChecked = nil
CHECKED_SIGNS = nil
UNOWN_DATA = nil
TRADE_DATA = nil
REQUEST_POKEMON = {108, 43, 120, 58, 172, 183, 25, 35}
LUCKY_NUMBER_TRADES = nil
SAVED_HINTS = {}
CAUGHT = {}
SEEN = {}
BATTLE_TOWER_TRAINERS = nil

if Highlight then
    HIGHLIGHT_LEVEL= {
        [0] = Highlight.Unspecified,
        [10] = Highlight.Unspecified,
        [20] = Highlight.Avoid,
        [30] = Highlight.Priority,
        [40] = Highlight.None,
        [100] = Highlight.Unspecified,
        [101] = Highlight.Priority,
        [102] = Highlight.NoPriority,
        [103] = Highlight.Priority,
        [104] = Highlight.Avoid,
        [105] = Highlight.Priority,
        [106] = Highlight.NoPriority,
        [107] = Highlight.Priority,
    }
end

HIGHLIGHT_PRIORITY =  {
    [Highlight.Priority] = 1, -- priority
    [Highlight.NoPriority] = 2, -- useful
    [Highlight.Avoid] = 3, -- trap
    [Highlight.Unspecified] = 4, -- filler
    [Highlight.None] = 5 -- none
}

function unloadWatches()
    for _, code in ipairs(gym_codes) do
        ScriptHost:RemoveWatchForCode(code)
    end
end

function loadWatches()
    for _, code in ipairs(gym_codes) do
        ScriptHost:AddWatchForCode(code, code, calculateEvoLevel)
    end
end

function onClear(slot_data)
    CUR_INDEX = -1
    resetLocations()
    resetItems()
    resetRequests()
    CAUGHT = {}
    SEEN = {}
    RECEIVED_FLY_UNLOCKS = {}
    Tracker:FindObjectForCode("magikarp_seen").Active = false
    setDexSearchPokedex(false)

    unloadWatches()
    
    -- resets unown codes
    for i = 1, 26 do
        local obj = Tracker:FindObjectForCode("UNOWN_" .. i)
        if obj then
            obj.Active = false
        end
    end
    Tracker:FindObjectForCode("UNOWN_SEEN_COUNT").AcquiredCount = 0
    Tracker:FindObjectForCode("UNOWN_CAUGHT_COUNT").AcquiredCount = 0

    for _, code in ipairs(FLAG_TRADE_CODES) do
        Tracker:FindObjectForCode(code).Active = false
    end
    for _, code in ipairs(FLAG_TRADE_DONE_CODES) do
        Tracker:FindObjectForCode(code).Active = false
    end

    -- reset shop codes
    for i, code in ipairs(FLAG_SHOP_J_CODES) do
        Tracker:FindObjectForCode(code).Active = false
    end
    for i, code in ipairs(FLAG_SHOP_K_CODES) do
        Tracker:FindObjectForCode(code).Active = false
    end

    PLAYER_ID = Archipelago.PlayerNumber or -1
    TEAM_NUMBER = Archipelago.TeamNumber or 0
    GAME = Archipelago:GetPlayerGame(PLAYER_ID)

    print(dump_table(slot_data))
    
    if GAME == "Pokemon Crystal" then
        local version_str = tostring(slot_data["apworld_version"])
        local first_two_dots = version_str:match("^([^.]+%.[^.]+)%.")

        if first_two_dots == "6.0" then
            update_layout_slot("tracker_default")
        else
            load_layout("tracker_default", "layouts/versionmismatch.json")
            return
        end
    else
        load_layout("tracker_default", "layouts/not_crystal.json")
    end


    POKEMON_TO_LOCATIONS = {}
    
    -- we now need to dedupe the list so we get unique IDs in each region.
    -- then we also dedupe contest_encounters and append them
    REGION_ENCOUNTERS = {}
    for region_key, dex_list in pairs(slot_data.region_encounters) do
        REGION_ENCOUNTERS[region_key] = dedupe_list(dex_list)
    end
    REGION_ENCOUNTERS["contest_encounters"] = dedupe_list(slot_data.contest_encounters)
    for trade_key, trade_data in pairs(slot_data.trades) do
        REGION_ENCOUNTERS[trade_key] = { tonumber(trade_data.received) }
    end

    for location, dex_list in pairs(REGION_ENCOUNTERS) do
        for _, dex_number in pairs(dex_list) do
            if POKEMON_TO_LOCATIONS[dex_number] == nil then
                POKEMON_TO_LOCATIONS[dex_number] = {}
            end
            table.insert(POKEMON_TO_LOCATIONS[dex_number], location)
        end
    end
    
    TRADE_DATA = slot_data.trades
    REQUEST_POKEMON = slot_data.request_pokemon
    LUCKY_NUMBER_TRADES = slot_data.lucky_number_trades
    UNOWN_DATA = slot_data.unown_signs
    
    -- This sets each Encounter location to however many unique encounters there are in it
    for region_key, location in pairs(ENCOUNTER_MAPPING) do
        local object = Tracker:FindObjectForCode(location)
        -- This isn't a temp fix after all. Since we use one table, some of these are going to be nil because of day/nite/morn <-> no split entries
        if REGION_ENCOUNTERS[region_key] ~= nil then
            object.AvailableChestCount = #REGION_ENCOUNTERS[region_key]
        end
    end
    
    EVOLUTION_DATA = slot_data.evolution_info
    BREEDING_DATA = slot_data.breeding_info
    setHMCompat(slot_data)

    -- Entrance randomization: full connection map (token -> token). The apworld sends
    -- `er_pairings`, a list of (source, target) connection-name pairs. A one-way pairing's
    -- target carries a " (one-way target)" suffix naming the connection whose DESTINATION
    -- side you land in; the suffixed name is itself a registry row (a landing).
    -- Connections are only revealed per-direction later, as warp IDs arrive in the
    -- DataStorage warps list.
    ENTRANCE_CONNECTIONS = {}
    if slot_data.er_pairings then
        for _, pair in ipairs(slot_data.er_pairings) do
            ENTRANCE_CONNECTIONS[pair[1]] = pair[2]
        end
    end
    resetEntrances()
    
    BATTLE_TOWER_TRAINERS = slot_data.battle_tower_trainer_permutation
    DEXSANITY_LOGIC = {Evolution = true, Breeding = true}

    for k, v in pairs(slot_data) do
        if SLOT_CODES[k] then
            local stage = (SLOT_CODES[k].mapping and SLOT_CODES[k].mapping[v] or v)
            Tracker:FindObjectForCode(SLOT_CODES[k].code).CurrentStage = stage
        elseif REQUIREMENT_CODES[k] then
			local item = REQUIREMENT_CODES[k].item
			item:setType(REQUIREMENT_CODES[k].mapping[v])
		elseif AMOUNT_CODES[k] then
			local item = AMOUNT_CODES[k].item
			item:setStage(v)
        elseif LIST_CODES[k] then
            for _, code in pairs(LIST_CODES[k].values) do
                Tracker:FindObjectForCode(code).CurrentStage = 0
            end
        
            for _, name in ipairs(v or {}) do
                local code = LIST_CODES[k].values[name]
                if code then
                    Tracker:FindObjectForCode(code).CurrentStage = 1
                end
            end
        elseif k == "precollected_tod" then
            if v == "Morn" then
                Tracker:FindObjectForCode("starttod").CurrentStage = 0
            elseif v == "Day" then
                Tracker:FindObjectForCode("starttod").CurrentStage = 1
            elseif v == "Nite" then
                Tracker:FindObjectForCode("starttod").CurrentStage = 2
            end
        elseif k == "trainersanity" then
            if #v == 0 then
                TRAINERS:setType("none")
            elseif #v == 374 and has("johto_only_off") then
                TRAINERS:setType("full")
            elseif #v == 243 and (has("johto_only_on") or has("johto_only_silver")) then
                TRAINERS:setType("full")
            else
                TRAINERS:setType("partial")
                TRAINERS:setStage(#v)
                resetTrainers()
                for _, value in ipairs(v) do
                    Tracker:FindObjectForCode("trainersanity_" .. value).Active = true
                end
            end
        elseif k == "dexsanity" then
            Tracker:FindObjectForCode("dexsanity").AcquiredCount = v
        elseif k == "dexsanity_logic" then
            DEXSANITY_LOGIC = {}
            for _, source in ipairs(v) do
                DEXSANITY_LOGIC[source] = true
            end
            for source, code in pairs(DEXSANITY_LOGIC_CODES) do
                Tracker:FindObjectForCode(code).Active = DEXSANITY_LOGIC[source] == true
            end
        elseif k == "maximum_evolution_level" then
            local val = tonumber(v) or 0
            if val == 100 then
                val = 99
            end
            makeDigits(val, "max_digit1", "max_digit2")
        elseif k == "evolution_gym_levels" then
            makeDigits(v, "yaml_digit1", "yaml_digit2")
        elseif k == "dexcountsanity" then
            makeDigits(v, "dexcountsanity_lastcheck_digit1", "dexcountsanity_lastcheck_digit2", "dexcountsanity_lastcheck_digit3")
        elseif k == "dexcountsanity_step" then
            makeDigits(v, "dexcountsanity_stepinterval_digit1", "dexcountsanity_stepinterval_digit2", "dexcountsanity_stepinterval_digit3")
        elseif k == "dexcountsanity_leniency" then
            makeDigits(v, "dexcountsanity_logicleniency_digit1", "dexcountsanity_logicleniency_digit2", "dexcountsanity_logicleniency_digit3")
        elseif k == "dexcountsanity_checks" then
            local val = tonumber(v) or 0
            makeDigits(v, "dexcountsanity_totalchecks_digit1", "dexcountsanity_totalchecks_digit2", "dexcountsanity_totalchecks_digit3")
            Tracker:FindObjectForCode("@ZDexsanity/Dexcountsanity/Total").AvailableChestCount = val
        elseif k == "dexsanity_pokemon" then
            local valid_ids = {}
            for i = 1, 251 do valid_ids[i] = true end
            local found = {}
            for _, num in ipairs(v) do
                if valid_ids[num] then
                    Tracker:FindObjectForCode("dexsanity_" .. num).Active = true
                    found[num] = true
                end
            end
            for i = 1, 251 do
                if not found[i] then
                    Tracker:FindObjectForCode("dexsanity_" .. i).Active = false
                end
            end
        elseif k == "logically_available_pokemon_count" then
            Tracker:FindObjectForCode("diploma_goal_count").AcquiredCount = tonumber(v)
        else
            -- print(string.format("No setting could be found for key: %s", k))
        end
    end
    
    if has("randomize_pokedex_startwith") then
        Tracker:FindObjectForCode("POKEDEX").Active = true
        setDexSearchPokedex(true)
    end

    local enforce = slot_data.enforce_wild_encounter_methods_logic
    for _, code in pairs(LIST_CODES.wild_encounter_methods_required.values) do
        local obj = Tracker:FindObjectForCode(code)
        if enforce == 1 and code ~= "encmethod_contest" and obj.CurrentStage == 0 then
            obj.CurrentStage = 2
        end
    end

    updateRemainingDexcountsanityChecks()
    showMonVisibility()
    
    -- tea function
    local stages = {
        ["0000"] = 0,
        ["0001"] = 1,
        ["0010"] = 2,
        ["0011"] = 3,
        ["0100"] = 4,
        ["0101"] = 5,
        ["0110"] = 6,
        ["0111"] = 7,
        ["1000"] = 8,
        ["1001"] = 9,
        ["1010"] = 10,
        ["1011"] = 11,
        ["1100"] = 12,
        ["1101"] = 13,
        ["1110"] = 14,
        ["1111"] = 15
    }

    -- Fetch Active values for north, east, south, west directions
    local tea_north = Tracker:FindObjectForCode("tea_north").Active and "1" or "0"
    local tea_east = Tracker:FindObjectForCode("tea_east").Active and "1" or "0"
    local tea_south = Tracker:FindObjectForCode("tea_south").Active and "1" or "0"
    local tea_west = Tracker:FindObjectForCode("tea_west").Active and "1" or "0"

    -- Concatenate values to form the key
    local key = tea_north .. tea_east .. tea_south .. tea_west

    -- Set CurrentStage for "tea"
    Tracker:FindObjectForCode("tea_guard").CurrentStage = stages[key]
    
    if PLAYER_ID>-1 then
        if string.lower(Archipelago:GetPlayerAlias(PLAYER_ID)):find("chrism") then
            Tracker:FindObjectForCode("chrism").CurrentStage = 1
        else
            Tracker:FindObjectForCode("chrism").CurrentStage = 0
        end
        updateEvents(1, 0)
        updateEvents(2, 0)
        updateEvents(3, 0)
        updateStatics(0)
        updateRocketTraps(0)
        updateVanillaKeyItems(0)
        updateShopEvents("J", 0)
        updateShopEvents("K", 0)
        updateBattleTowerTiers({})

        local suffix = TEAM_NUMBER .. "_" .. PLAYER_ID
        local function makeID(s) return "pokemon_crystal_" .. s .. suffix end
        
        IDs = {
            EVENT      = makeID("events_"),
            EVENT2     = makeID("events_2_"),
            EVENT3     = makeID("events_3_"),
            STATIC     = makeID("statics_"),
            ROCKETTRAP = makeID("rockettraps_"),
            KEY        = makeID("keys_"),
            SEEN       = makeID("seen_pokemon_"),
            CAUGHT     = makeID("caught_pokemon_"),
            SIGN       = makeID("signs_"),
            UNOWN      = makeID("unowns_"),
            TRADE      = makeID("trades_"),
            TRADE_DONE = makeID("trades_finished_"),
            HINT       = "_read_hints_" .. suffix,
            SHOP_K     = makeID("seen_kanto_marts_"),
            SHOP_J     = makeID("seen_johto_marts_"),
            ENTRANCE   = makeID("warps_"),
            FLYUNLOCK  = makeID("fly_unlocks_"),
            BATTLETOWER= makeID("battle_tower_"),
        }
        for _, id in pairs(IDs) do
            Archipelago:SetNotify({id})
            Archipelago:Get({id})
        end
    end

    if refreshERCategories then
        refreshERCategories()
    end
    setupFlyDestinations(slot_data)
    loadWatches()

end

--- Point every fly unlock at its destination for this seed. Defaults to each town's vanilla
--- region (behaviour unchanged), overridden from slot_data.fly_destinations -- a list of
--- [map_name, warp_index] indexed by FlyRegion id -- when fly destinations are randomized.
--- FLY_ARRIVAL_REGIONS turns each warp into its landing region; connect_fly reads FLY_DESTINATIONS
--- at discover time, so updating the table (+ invalidating the cache) reroutes the fly edges.
function setupFlyDestinations(slot_data)
    for token, region in pairs(FLY_VANILLA_REGIONS) do
        FLY_DESTINATIONS[token] = region
    end
    setupFlyIndexTokens(slot_data.johto_only or 0)
    local dests = slot_data.fly_destinations
    if dests then
        for i, warp in ipairs(dests) do
            local token = FLY_INDEX_TOKENS[i]
            local region = token and FLY_ARRIVAL_REGIONS[string.format("%s:%d", warp[1], warp[2])]
            if token and region then
                FLY_DESTINATIONS[token] = region
            end
        end
    end
    if createFlyDestinationItems then
        createFlyDestinationItems() -- refresh the (already-created) display badges
    end
    if InvalidateCanReach then
        InvalidateCanReach()
    end
end

FLY_UNLOCK_ITEM_BASE = 1536 -- 0x400 | FLAG_ITEM_OFFSET

function onItem(index, item_id, item_name, player_number)
    if index <= CUR_INDEX then
        return
    end
    CUR_INDEX = index;
    local v = ITEM_MAPPING[item_id]
    if item_id >= FLY_UNLOCK_ITEM_BASE + 1 and item_id <= FLY_UNLOCK_ITEM_BASE + #FLY_REGION_TOKENS then
        -- "Fly Unlock N" (randomize_fly_destinations): N is seed order, not FlyRegion id
        local token = FLY_INDEX_TOKENS[item_id - FLY_UNLOCK_ITEM_BASE]
        v = token and ("flyunlock_" .. token)
    end
    if not v then
        --print(string.format("onItem: could not find item mapping for id %s", item_id))
        return
    end

    if v:sub(1, 10) == "flyunlock_" then
        RECEIVED_FLY_UNLOCKS[v] = true
        if has(v) then
            local upd = Tracker:FindObjectForCode("update")
            upd.Active = not upd.Active
        end
    end

    if v == "PROGRESSIVE_ROD" then
        if has("GOOD_ROD") then
            Tracker:FindObjectForCode("SUPER_ROD").Active = true
        elseif has("OLD_ROD") then
            Tracker:FindObjectForCode("GOOD_ROD").Active = true
        else
            Tracker:FindObjectForCode("OLD_ROD").Active = true
        end
        return
    end

    if v == "pokedex" then
        setDexSearchPokedex(true)
    end

    local obj = Tracker:FindObjectForCode(v)
    if obj then
        if v == "BLUE_CARD_POINT" then
            obj.CurrentStage = obj.CurrentStage + 1
        elseif v == "AERODACTYL_TILE" or v == "HO-OH_TILE" or v == "KABUTO_TILE" or v == "OMANYTE_TILE" or v == "BATTLE_TOWER_TIER_UNLOCK" then
            obj.AcquiredCount = obj.AcquiredCount + 1
        else
            obj.Active = true
        end
    else
        print(string.format("onItem: could not find object for code %s", v))
    end
end

---- we use this for hint tracking
CLEARED_LOCATIONS = {}

-- called when a location gets cleared
function onLocation(location_id, location_name)
    local v = LOCATION_MAPPING[location_id]
    if not v then
        print(string.format("onLocation: could not find location mapping for id %s", location_id))
        return
    end
    
    local obj = Tracker:FindObjectForCode(v)
    if obj then
    	if v:sub(1, 1) == "@" then
    		obj.AvailableChestCount = obj.AvailableChestCount - 1
            local current_total = CLEARED_LOCATIONS[v] or 0
            CLEARED_LOCATIONS[v] = current_total + 1
    	elseif obj.Type == "progressive" then
    		obj.CurrentStage = obj.CurrentStage + 1
    	else
    		obj.Active = true
    	end
    else
    	print(string.format("onLocation: could not find object for code %s", v))
    end
    
    local id_str = tostring(location_id)
    if #id_str == 5 and id_str:sub(1, 2) == "20" then
        updateRemainingDexcountsanityChecks()
    end

    if LUCKY_NUMBER_PRIZE_IDS[location_id] then
        updatePokemon()
    end

    syncRequests()
end


function onNotify(key, value, old_value)
    if value ~= nil and value ~= 0 then
        if key == IDs.EVENT then
            updateEvents(1, value)
        elseif key == IDs.EVENT2 then
            updateEvents(2, value)
        elseif key == IDs.EVENT3 then
            updateEvents(3, value)
        elseif key == IDs.STATIC then
            updateStatics(value)
            updatePokemon()
        elseif key == IDs.KEY then
            updateVanillaKeyItems(value)
        elseif key == IDs.CAUGHT then
            CAUGHT = value
            updatePokemon()
        elseif key == IDs.SEEN then
            SEEN = value
            if not has("magikarp_seen") and table_contains(SEEN, 129) then
                Tracker:FindObjectForCode("magikarp_seen").Active = true
            end
            updatePokemon()
        elseif key == IDs.ROCKETTRAP then
            updateRocketTraps(value)
            updatePokemon()
        elseif key == IDs.SIGN then
            updateSigns(value)
            Tracker:FindObjectForCode("update").Active = not Tracker:FindObjectForCode("update").Active
        elseif key == IDs.UNOWN then
            updateUnown(value)
        elseif key == IDs.TRADE then
            updateTrades(value, FLAG_TRADE_CODES)
            updatePokemon()
        elseif key == IDs.TRADE_DONE then
            updateTrades(value, FLAG_TRADE_DONE_CODES)
            updatePokemon()
        elseif key == IDs.HINT then
            SAVED_HINTS = value
            updateHints()
            updatePokemon()
            updateShops()
        elseif key == IDs.SHOP_J then
            updateShopEvents("J", value)
        elseif key == IDs.SHOP_K then
            updateShopEvents("K", value)
        elseif key == IDs.ENTRANCE then
            updateEntrances(value)
        elseif key == IDs.FLYUNLOCK then
            updateFlyunlock(value)
        elseif key == IDs.BATTLETOWER then
            updateBattleTowerTiers(value)
        end
    end
end

-- Clears every entrance item's revealed connection state (called on each connect).
function resetEntrances()
    if not ENTRANCE_ITEMS then
        return
    end
    for _, item in pairs(ENTRANCE_ITEMS) do
        item:reset()
    end
end

-- Reveals directed connections for every entrance ID in the DataStorage "entered" list.
-- Each entered id reveals: item(id).forwardTarget = its exit, item(exit).reverseSource = id.
-- On a coupled seed the opposite direction of a two-way connection is implied by the one
-- that was entered, so reveal both halves at once (item(id).reverseSource = its exit,
-- item(exit).forwardTarget = id) -- either ID entered shows the <-> badge on both sides.
-- One-way pairings stay directed even when coupled.
---@param list integer[]  loose list of entrance IDs that have been entered into
function updateEntrances(list)
    if type(list) ~= "table" or not ENTRANCE_ITEMS then
        return
    end
    local coupled = has("coupled_entrances_on")
    for _, id in ipairs(list) do
        local row = ResolveEntranceRow(id)
        if row then
            local token = row.token
            local exit = ENTRANCE_CONNECTIONS[token]
            if exit then
                local both = coupled and not ENTRANCE_REGISTRY[exit].landing
                local item = ENTRANCE_ITEMS[token]
                if item then
                    item:setForward(exit)
                    if both then
                        item:setReverse(exit)
                    end
                end
                local target = ENTRANCE_ITEMS[exit]
                if target then
                    target:setReverse(token)
                    if both then
                        target:setForward(token)
                    end
                end
            end
        end
    end
    if InvalidateCanReach then
        InvalidateCanReach()
    end
    -- force a logic re-evaluation (same idiom the pack uses after updateSigns)
    local upd = Tracker:FindObjectForCode("update")
    if upd then
        upd.Active = not upd.Active
    end
end

function updateShopEvents(region, value)
    if value ~= nil then
        local list = _G["FLAG_SHOP_" .. region .. "_CODES"]
        
        for i, code in ipairs(list) do
            local bit = (value >> (i - 1)) & 1
            Tracker:FindObjectForCode(code).Active = (bit == 1)
        end
    end
    updateShops()
end

function updateShops()
    if has("auto_shop_markoff_false") then return end

    local unbought = {}
    for _, location in pairs(SHOP_MAPPING) do
        unbought[location] = 0
    end
    for _, hint in ipairs(SAVED_HINTS) do
        local location = LOCATION_MAPPING[hint.location]
        if hint.finding_player == PLAYER_ID and not hint.found and hint.item_flags & 1 == 1 and unbought[location] then
            unbought[location] = unbought[location] + 1
        end
    end

    for event, location in pairs(SHOP_MAPPING) do
        if has(event) then
            Tracker:FindObjectForCode(location).AvailableChestCount = unbought[location]
        end
    end
end

function toggleShopMarkoff()
    if has("auto_shop_markoff_true") then
        updateShops()
        return
    end

    for event, location in pairs(SHOP_MAPPING) do
        if has(event) then
            local obj = Tracker:FindObjectForCode(location)
            local cleared = CLEARED_LOCATIONS[location] or 0
            local hinted = CLEARED_HINTS[location] or 0
            obj.AvailableChestCount = obj.ChestCount - cleared - hinted
        end
    end
end

function updateEvents(register, value)
    if value ~= nil then
        local list = _G["FLAG_EVENT_" .. tostring(register) .. "_CODES"]
        
        for i, code in ipairs(list) do
            local bit = (value >> (i - 1)) & 1
            Tracker:FindObjectForCode(code).Active = (bit == 1)
        end
    end
end

function updateFlyunlock(value)
    if value ~= nil then
        local tokens = has("randomize_fly_destinations_on") and FLY_INDEX_TOKENS or FLY_REGION_TOKENS
        for i, token in ipairs(tokens) do
            if (value >> (i - 1)) & 1 == 1 then
                Tracker:FindObjectForCode("flyunlock_" .. token).Active = true
            end
        end
    end
end

function updateBattleTowerTiers(value)
    for _, code in ipairs(FLAG_BATTLE_TOWER_TIER_CODES) do
        Tracker:FindObjectForCode(code).Active = false
    end
    for _, tier in ipairs(value) do
        Tracker:FindObjectForCode(FLAG_BATTLE_TOWER_TIER_CODES[tier + 1]).Active = true
    end
end

function updateStatics(value)
    if value ~= nil then
        for i, code in ipairs(FLAG_STATIC_CODES) do
            local obj = Tracker:FindObjectForCode(code)
            if obj ~= nil then
                obj.Active = false
            end
            local bit = value >> (i - 1) & 1
            if #code > 0 then
                Tracker:FindObjectForCode(code).Active = Tracker:FindObjectForCode(code).Active or bit
            end
        end
    end
end

function updateRocketTraps(value)
    if value ~= nil then
        local statusMap = {}

        for i, code in ipairs(FLAG_ROCKETTRAPS_CODES) do
            if #code > 0 then
                local bit = (value >> (i - 1)) & 1
                statusMap[code] = (statusMap[code] or 0) | bit
            end
        end

        for code, _ in pairs(statusMap) do
            local obj = Tracker:FindObjectForCode(code)
            if obj ~= nil then
                obj.Active = false
            end
        end

        for code, bit in pairs(statusMap) do
            if bit == 1 then
                local obj = Tracker:FindObjectForCode(code)
                if obj ~= nil then
                    obj.Active = true
                end
            end
        end
    end
end


function updateTrades(value, codes)
    if value ~= nil then
        for _, intVal in ipairs(value) do
            local code = codes[intVal + 1]
            if code then
                local obj = Tracker:FindObjectForCode(code)
                if obj then
                    obj.Active = true
                end
            end
        end
   end
end


function updateVanillaKeyItems(value)
    if value ~= nil then
        for i, obj in ipairs(FLAG_ITEM_CODES) do
            local bit = value >> (i - 1) & 1
            if obj.codes and (obj.option == nil or has(obj.option)) then
                for i, code in ipairs(obj.codes) do
                    Tracker:FindObjectForCode(code).Active = Tracker:FindObjectForCode(code).Active or bit
                    if code == "POKEDEX" and bit == 1 then
                        setDexSearchPokedex(true)
                    end
                end
            end
        end
    end
end

function updateUnown(value)
    for i = 1, 26 do
        if table_contains(value, i) then
            Tracker:FindObjectForCode("UNOWN_"..i).Active = true
        end
    end
    updateSigns()
end

function updateSigns(checked_signs)
    if checked_signs ~= nil then
        CHECKED_SIGNS = checked_signs
    end
    CHECKED_SIGNS = CHECKED_SIGNS or {}

    allChecked = true
    for key, _ in pairs(UNOWN_DATA) do
        if not table_contains(CHECKED_SIGNS, key) then
            allChecked = false
            break
        end
    end
    
    local value = nil
    local letter = nil
    
    for _, sign in ipairs(CHECKED_SIGNS) do
        if not UNOWN_DATA[sign] then
            Tracker:FindObjectForCode(SIGN_MAPPING[sign]).AvailableChestCount = 0
        else
            if UNOWN_DATA[sign] ~= nil then
                value = UNOWN_DATA[sign]
                letter = value:sub(#value, #value)
                letter = string.byte(letter) - string.byte("A") + 1
            end
    
            if has("UNOWN_"..letter) then
                Tracker:FindObjectForCode(SIGN_MAPPING[sign]).AvailableChestCount = 0
            end
        end 
    end
    
    if allChecked == true then
        for sign, _ in pairs(SIGN_MAPPING) do
            if UNOWN_DATA[sign] == nil then
                Tracker:FindObjectForCode(SIGN_MAPPING[sign]).AvailableChestCount = 0
            end
        end
    end

    updateUnownCounts()
end

function updateUnownCounts()
    local revealed = {}
    local seen_count = 0

    for _, sign in ipairs(CHECKED_SIGNS) do
        local value = UNOWN_DATA[sign]
        if value then
            local letter = string.byte(value:sub(#value, #value)) - string.byte("A") + 1
            if not revealed[letter] then
                revealed[letter] = true
                seen_count = seen_count + 1
            end
        end
    end

    local caught_count = 0
    for i = 1, 26 do
        if Tracker:FindObjectForCode("UNOWN_"..i).Active then
            caught_count = caught_count + 1
        end
    end

    Tracker:FindObjectForCode("UNOWN_SEEN_COUNT").AcquiredCount = seen_count
    Tracker:FindObjectForCode("UNOWN_CAUGHT_COUNT").AcquiredCount = caught_count
end

CAUGHT_COUNT = 0

LUCKY_NUMBER_PRIZE_IDS = {[370] = true, [372] = true, [374] = true}

function luckyNumberTradesPending()
    if not has("luckynumbershow_on") then
        return false
    end
    for id, _ in pairs(LUCKY_NUMBER_PRIZE_IDS) do
        if not CLEARED_LOCATIONS[LOCATION_MAPPING[id]] then
            return true
        end
    end
    return false
end

function updatePokemon()
    CAUGHT_COUNT = 0
    for dex_number = 1, 251 do
        if table_contains(CAUGHT, dex_number) then
            Tracker:FindObjectForCode("pokemon_" .. dex_number).Active = true
            CAUGHT_COUNT = CAUGHT_COUNT + 1
        else
            Tracker:FindObjectForCode("pokemon_" .. dex_number).Active = false
        end
    end

    if has("encounter_tracking_off") then
        syncRequests()
        return
    end

    if has("encounter_tracking_strict") or has("encounter_tracking_loose") then
        resetEvolutionsanityData()
        updateEvolutionInfo()
        updateBreedingInfo()
        
        local regionObjects = {}
        local baseCounts = {}
        local pendingDecrements = {}
        
        for region_key, location in pairs(ENCOUNTER_MAPPING) do
            if REGION_ENCOUNTERS[region_key] then
                regionObjects[region_key] = Tracker:FindObjectForCode(location)
                baseCounts[region_key] = #REGION_ENCOUNTERS[region_key]
                pendingDecrements[region_key] = 0
            end
        end

        for dex_number, locations in pairs(POKEMON_TO_LOCATIONS) do
            local dexcode = Tracker:FindObjectForCode("dexsanity_" .. dex_number)
            local dexloc = Tracker:FindObjectForCode("dexsanity_check_" .. dex_number)
            
            local is_caught = table_contains(CAUGHT, dex_number)
            local is_seen = table_contains(SEEN, dex_number)

            if has("all_pokemon_seen_true") then
                is_seen = true
            end
            
            local should_decrement = false

            if is_caught then
                should_decrement = true
            elseif is_seen and (dexloc.Active or not dexcode.Active) and has("encounter_tracking_loose") then
                should_decrement = true
            end
            
            if should_decrement == false then
                if has("hint_tracking_on_plus") and SAVED_HINTS ~= nil then
                    local padded_dex_number = 10000 + dex_number
                    for _, hint in pairs(SAVED_HINTS) do
                        if hint.finding_player == PLAYER_ID and hint.found == false then
                            if padded_dex_number == hint.location then
                                local level = 0
                                if hint.status == 0 then
                                    level = HIGHLIGHT_LEVEL[100 + hint.item_flags]
                                else
                                    level = HIGHLIGHT_LEVEL[hint.status]
                                end
                                if level ~= Highlight.Priority then
                                    should_decrement = true
                                    break
                                end
                            end
                        end
                        if should_decrement then break end
                    end
                end
            end

            if should_decrement then
                for _, location in pairs(locations) do
                    local object_name = ENCOUNTER_MAPPING[location]
                    if object_name ~= nil then
                        local object = Tracker:FindObjectForCode(object_name)
                        if object then
                            if string.sub(location, 1, 7):lower() == "static_" or string.sub(location, 1, 6):lower() == "trade_" then
                                local event_code = Tracker:FindObjectForCode(location)
                                if (event_code and event_code.Active) or (CLEARED_ENC_HINTS[object_name] ~= nil) then
                                    pendingDecrements[location] = pendingDecrements[location] + 1
                                end
                            else
                                pendingDecrements[location] = pendingDecrements[location] + 1
                            end
                        end
                    end
                end
            end
        end
        
        for region_key, object in pairs(regionObjects) do
            object.AvailableChestCount = baseCounts[region_key] - pendingDecrements[region_key]
        end

        if luckyNumberTradesPending() then
            for _, code in ipairs(FLAG_TRADE_CODES) do
                regionObjects[code].AvailableChestCount = has(code .. "_DONE") and 0 or 1
            end
        end
    end

    for _, location in pairs(ENCOUNTER_MAPPING) do
        if location and location:sub(1, 1) == "@" then
            local obj = Tracker:FindObjectForCode(location)
            if obj and obj.AvailableChestCount == 0 then
                obj.Highlight = 0
            end
        end
    end

    if DEXSEARCH_ID then
        applyDexSearch()
    end
    syncRequests()
end

function resetEvolutionsanityData()
    for _, evo_string in pairs(EVO_LOC_MAPPING) do
        if  evo_string ~= "Nidorina"
        and evo_string ~= "Nidoqueen"
        and evo_string ~= "Ditto"
        and evo_string ~= "Pichu"
        and evo_string ~= "Cleffa"
        and evo_string ~= "Igglybuff"
        and evo_string ~= "Togepi"
        and evo_string ~= "Unown"
        and evo_string ~= "Tyrogue"
        and evo_string ~= "Smoochum"
        and evo_string ~= "Elekid"
        and evo_string ~= "Magby"
        then
            local breed_loc = Tracker:FindObjectForCode("@Breeding/Breed " .. evo_string .. "/Breed " .. evo_string)
            if breed_loc then
                breed_loc.AvailableChestCount = 1
            end
        end
    end
    
    for from_id, evolutions in pairs(EVOLUTION_DATA) do
        local evo_string = EVO_LOC_MAPPING[tonumber(from_id)]
        if evo_string then
            for _, evo in ipairs(evolutions) do
                if EVOLUTION_METHOD_MAP[evo.method] then
                    local method_result = EVOLUTION_METHOD_MAP[evo.method](evo.condition)
                    if method_result then
                        local loc = Tracker:FindObjectForCode("@Evolving/Evolve " .. evo_string .. "/" .. method_result)
                        if loc then
                            loc.AvailableChestCount = 1
                        end
                    end
                end
            end
        end
    end
end


function updateEvolutionInfo()
    for _, caught_id in pairs(CAUGHT) do
        for from_id, evolutions in pairs(EVOLUTION_DATA) do
            for _, evo in ipairs(evolutions) do
                if evo.into == caught_id then
                    local evo_string = EVO_LOC_MAPPING[tonumber(from_id)]
                    if evo_string and EVOLUTION_METHOD_MAP[evo.method] then
                        local method_result = EVOLUTION_METHOD_MAP[evo.method](evo.condition)
                        if method_result then
                            local loc = Tracker:FindObjectForCode("@Evolving/Evolve " .. evo_string .. "/" .. method_result)
                            if loc then
                                loc.AvailableChestCount = 0
                            end
                        end
                    end
                end
            end
        end
    end
end

function updateBreedingInfo()
    for first_id, second_id in pairs(BREEDING_DATA) do
        for _, caught_id in pairs(CAUGHT) do
            if second_id == caught_id or (second_id == 29 and caught_id == 32) then
                local evo_string = EVO_LOC_MAPPING[tonumber(first_id)]
                if evo_string then
                    local loc = Tracker:FindObjectForCode("@Breeding/Breed " .. evo_string .. "/Breed " .. evo_string)
                    if loc then
                        loc.AvailableChestCount = 0
                    end
                end
            end
        end
    end
end

function calculateEvoLevel()  
    local yaml_value = getDigits("yaml_digit1", "yaml_digit2")
    local gym_value = tonumber(gyms())
    
    local result = math.min(99, yaml_value * gym_value)

    makeDigits(result, "result_digit1", "result_digit2")
end

function toggleHints()
    if has("hint_tracking_off") then
        updatePokemon()
        resetHints()
        updateShops()
    elseif has("hint_tracking_on") then
        resetHints()
        updateHints()
        updatePokemon()
        updateShops()
    elseif has("hint_tracking_on_plus") then
        updateHints()
        updatePokemon()
        updateShops()
    end
end

function resetHints()
    CLEARED_HINTS = {}
    for _, hint in ipairs(SAVED_HINTS) do
        if hint.finding_player == PLAYER_ID then
            local mapped = LOCATION_MAPPING[hint.location]
            local locations = (type(mapped) == "table") and mapped or { mapped }
    
            for _, location in ipairs(locations) do
                -- Only sections (items don't support Highlight)
                if location:sub(1, 1) == "@" then
                    local obj = Tracker:FindObjectForCode(location)
                    local final_value = obj.ChestCount
                    local cleared = CLEARED_LOCATIONS[location] or 0
                    final_value = final_value - cleared
                    obj.AvailableChestCount = final_value
                    obj.Highlight = 0
                end
            end
        end
    end
    
    for _, location in pairs(ENCOUNTER_MAPPING) do
        if location and location:sub(1, 1) == "@" then
            local obj = Tracker:FindObjectForCode(location)
            obj.Highlight = 0
        end
    end

    syncRequests()
end

CLEARED_HINTS = {}
CLEARED_ENC_HINTS = {}
function updateHints()
    if not Highlight then return end
    if has("hint_tracking_off") then return end

    CLEARED_HINTS = {}
    CLEARED_ENC_HINTS = {}

    for _, location in pairs(LOCATION_MAPPING) do
        if location:sub(1, 1) == "@" then
            local obj = Tracker:FindObjectForCode(location)
            obj.Highlight = 0
        end
    end
    for _, location in pairs(ENCOUNTER_MAPPING) do
        if location:sub(1, 1) == "@" then
            local obj = Tracker:FindObjectForCode(location)
            obj.Highlight = 0
        end
    end

    local tracking_plus = has("hint_tracking_on_plus")
    for _, hint in ipairs(SAVED_HINTS) do
        if hint.finding_player == PLAYER_ID then
            
            local mapped = LOCATION_MAPPING[hint.location]
            local incoming_val = 0
            
            if hint.status == 0 then
                incoming_val = HIGHLIGHT_LEVEL[100 + hint.item_flags]
            else
                incoming_val = HIGHLIGHT_LEVEL[hint.status]
            end

            -- Special handling for Pokémon locations (10001–10251)
            if hint.location >= 10001 and hint.location <= 10251 then
                local poke_id = hint.location - 10000
                local poke_locations = POKEMON_TO_LOCATIONS[poke_id]

                if poke_locations then
                    for _, encounter_key in pairs(poke_locations) do
                        local mapped_location = ENCOUNTER_MAPPING[encounter_key]
                        if mapped_location and mapped_location:sub(1, 1) == "@" then
                            local obj = Tracker:FindObjectForCode(mapped_location)
    
                            if tracking_plus then
                                if hint.found == false then
                                    if incoming_val == Highlight.Priority then
                                        obj.Highlight = incoming_val
                                    else
                                        CLEARED_ENC_HINTS[mapped_location] = 1
                                    end
                                end
                            else
                                local current_val = obj.Highlight
                                if current_val == nil or HIGHLIGHT_PRIORITY[incoming_val] < HIGHLIGHT_PRIORITY[current_val] then
                                    obj.Highlight = incoming_val
                                end
                            end
                        end
                    end
                end

                goto continue_hint
            end

            local locations = (type(mapped) == "table") and mapped or { mapped }
            
            for _, location in ipairs(locations) do
                if location:sub(1, 1) == "@" then
                    local obj = Tracker:FindObjectForCode(location)
    
                    if tracking_plus then
                        if hint.found == false then
                            if incoming_val == Highlight.Priority then
                                obj.Highlight = incoming_val
                            else
                                local current_total = CLEARED_HINTS[location] or 0
                                CLEARED_HINTS[location] = current_total + 1
                            end
                        end
                    else
                        local current_val = obj.Highlight
                        if current_val == nil or HIGHLIGHT_PRIORITY[incoming_val] < HIGHLIGHT_PRIORITY[current_val] then
                            obj.Highlight = incoming_val
                        end
                    end
                end
            end

            ::continue_hint::
        end
    end

    if tracking_plus then
        for location, count in pairs(CLEARED_HINTS) do
            local obj = Tracker:FindObjectForCode(location)
            local cleared = CLEARED_LOCATIONS[location] or 0
            obj.AvailableChestCount = obj.ChestCount - count - cleared
            updateShops()
            if obj.AvailableChestCount == 0 then
                obj.Highlight = Highlight.None
            end
        end
    end

    syncRequests()
end


-- Store last map values
last_map_group = nil
last_map_number = nil

function onMap(value)
    -- capture the last warp/spawn id for route mode (independent of automap)
    if value ~= nil and value["data"] ~= nil then
        local rslot = getDigits("slotdigit_1", "slotdigit_2", "slotdigit_3")
        local warp_id = value["data"]["lastWarp_0"]
        if warp_id == nil then
            warp_id = value["data"]["lastWarp_" .. rslot]
        end
        if warp_id ~= nil and SetLastWarp then
            SetLastWarp(warp_id)
        end
    end

    if has("automap_on") and value ~= nil and value["data"] ~= nil then
        local slot = getDigits("slotdigit_1", "slotdigit_2", "slotdigit_3")
        
        if (value["data"]["mapGroup_0"] ~= nil) or (value["data"]["mapGroup_"..slot] ~= nil) then

            local map_group = value["data"]["mapGroup_0"] or value["data"]["mapGroup_"..slot]
            local map_number = value["data"]["mapNumber_0"] or value["data"]["mapNumber_"..slot]
        
            -- This whole thing about SSAQUA exists to properly show west- or eastbound
            local ssaqua = Tracker:FindObjectForCode("ssaqua")
    
            -- Detect map transition logic
            if last_map_group == 15 and last_map_number == 1 and map_group == 15 and map_number == 3 then
                ssaqua.CurrentStage = 1
            elseif last_map_group == 15 and last_map_number == 2 and map_group == 15 and map_number == 3 then
                ssaqua.CurrentStage = 2
            end
    
            -- Check and possibly modify map_group based on conditions
            if map_group == 15 then
                if ssaqua.CurrentStage == 1 then
                    map_group = 115
                elseif ssaqua.CurrentStage == 2 then
                    map_group = 215
                end
            end
    
            -- Access correct mapping and activate tabs
            local tabs = MAP_MAPPING[map_group] and MAP_MAPPING[map_group][map_number]
            
            for i, tab in ipairs(tabs) do
                Tracker:UiHint("ActivateTab", tab)
            end
            
    
            -- Save last processed map
            last_map_group = value["data"]["mapGroup_0"] or value["data"]["mapGroup_"..slot]
            last_map_number = value["data"]["mapNumber_0"] or value["data"]["mapNumber_"..slot]
        end
    end
end

Archipelago:AddClearHandler("clear handler", onClear)
Archipelago:AddItemHandler("item handler", onItem)
Archipelago:AddLocationHandler("location handler", onLocation)
Archipelago:AddSetReplyHandler("notify handler", onNotify)
Archipelago:AddRetrievedHandler("notify launch handler", onNotify)
Archipelago:AddBouncedHandler("map handler", onMap)
