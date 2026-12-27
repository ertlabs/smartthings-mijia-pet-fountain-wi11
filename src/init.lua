-- Mijia / MMGG pet drinking fountain (mmgg.pet_waterer.wi11)
-- Local control over MIoT. See README.md for the full property map.

local Driver = require "st.driver"
local capabilities = require "st.capabilities"
local log = require "log"

local discovery = require "discovery"
local miot = require "miot"

-- MIoT property map, taken from
-- urn:miot-spec-v2:device:pet-drinking-fountain:0000A067:mmgg-wi11:1
local FOUNTAIN_SIID = 2
local POWER_PIID = 1
local FAULT_PIID = 2
local MODE_PIID = 3

local FILTER_SIID = 3
local FILTER_LEFT_PIID = 1
local FILTER_RESET_AIID = 1
local FILTER_MAX_DAYS = 30

local LIGHT_SIID = 4
local LIGHT_PIID = 1

local COTTON_SIID = 5
local COTTON_LEFT_PIID = 1
local COTTON_RESET_AIID = 1

local CLEAN_SIID = 6
local CLEAN_LEFT_PIID = 1
local CLEAN_RESET_AIID = 1

local ALERT_SIID = 7
local NO_WATER_PIID = 1
local NO_WATER_TIME_PIID = 2
local PUMP_BLOCK_PIID = 3
local LID_UP_PIID = 4

local DEFAULT_POLL_SECONDS = 60
local POLL_TIMER = "poll_timer"

local fountainNoWater = capabilities["valleyresearch51028.petFountainNoWater"]
local fountainDryTime = capabilities["valleyresearch51028.petFountainDryTime"]
local fountainPumpBlocked = capabilities["valleyresearch51028.petFountainPumpBlocked"]
local fountainLidUp = capabilities["valleyresearch51028.petFountainLidUp"]
local fountainMode = capabilities["valleyresearch51028.petFountainMode"]
local fountainLight = capabilities["valleyresearch51028.petFountainIndicatorLight"]
local fountainCotton = capabilities["valleyresearch51028.petFountainCottonLife"]
local fountainClean = capabilities["valleyresearch51028.petFountainCleanDue"]
local fountainFault = capabilities["valleyresearch51028.petFountainFault"]

local MODE_TO_ST = { [1] = "common", [2] = "smart" }
local MODE_TO_MIOT = { common = 1, smart = 2 }

-- The device answers with real booleans, so a plain truth test is safe here.
-- Do not swap this for `value ~= 0`: in Lua zero is truthy and that would
-- invert every flag if a firmware ever returned numbers instead.
local function bool_to_st(value)
    if value == true then return "on" end
    if value == false then return "off" end
    -- Numeric fallback, in case a firmware revision returns 0/1.
    if type(value) == "number" then
        return value ~= 0 and "on" or "off"
    end
    return "off"
end

local function get_device_config(device)
    local ip = device.preferences.ipAddress
    local token = device.preferences.token
    if ip and ip ~= "" and token and #token == 32 and token:match("^[0-9a-fA-F]+$") then
        return ip, token
    end
    return nil, nil
end

local function days_to_percent(days)
    if type(days) ~= "number" then return nil end
    local pct = math.floor((days / FILTER_MAX_DAYS) * 100 + 0.5)
    if pct < 0 then pct = 0 end
    if pct > 100 then pct = 100 end
    return pct
end

local function emit_property(device, siid, piid, value)
    if value == nil then return end

    if siid == FOUNTAIN_SIID then
        if piid == POWER_PIID then
            device:emit_event(value and capabilities.switch.switch.on()
                                    or capabilities.switch.switch.off())
        elseif piid == FAULT_PIID then
            local state = (value == 0) and "noFaults" or "fault"
            device:emit_event(fountainFault.fault({ value = state }))
        elseif piid == MODE_PIID then
            device:emit_event(fountainMode.mode({ value = MODE_TO_ST[value] or "common" }))
        end

    elseif siid == FILTER_SIID and piid == FILTER_LEFT_PIID then
        local pct = days_to_percent(value)
        if pct then
            device:emit_event(capabilities.filterState.filterLifeRemaining(pct))
        end

    elseif siid == LIGHT_SIID and piid == LIGHT_PIID then
        device:emit_event(fountainLight.light({ value = bool_to_st(value) }))

    elseif siid == COTTON_SIID and piid == COTTON_LEFT_PIID then
        device:emit_event(fountainCotton.cottonLife({ value = value, unit = "d" }))

    elseif siid == CLEAN_SIID and piid == CLEAN_LEFT_PIID then
        device:emit_event(fountainClean.cleanTime({ value = value, unit = "d" }))

    elseif siid == ALERT_SIID then
        if piid == NO_WATER_PIID then
            device:emit_event(fountainNoWater.noWater({ value = bool_to_st(value) }))
        elseif piid == NO_WATER_TIME_PIID then
            device:emit_event(fountainDryTime.noWaterTime({ value = value, unit = "min" }))
        elseif piid == PUMP_BLOCK_PIID then
            device:emit_event(fountainPumpBlocked.pumpBlocked({ value = bool_to_st(value) }))
        elseif piid == LID_UP_PIID then
            device:emit_event(fountainLidUp.lidUp({ value = bool_to_st(value) }))
        end
    end
end

local POLL_PROPERTIES = {
    { siid = FOUNTAIN_SIID, piid = POWER_PIID },
    { siid = FOUNTAIN_SIID, piid = FAULT_PIID },
    { siid = FOUNTAIN_SIID, piid = MODE_PIID },
    { siid = FILTER_SIID, piid = FILTER_LEFT_PIID },
    { siid = LIGHT_SIID, piid = LIGHT_PIID },
    { siid = COTTON_SIID, piid = COTTON_LEFT_PIID },
    { siid = CLEAN_SIID, piid = CLEAN_LEFT_PIID },
    { siid = ALERT_SIID, piid = NO_WATER_PIID },
    { siid = ALERT_SIID, piid = NO_WATER_TIME_PIID },
    { siid = ALERT_SIID, piid = PUMP_BLOCK_PIID },
    { siid = ALERT_SIID, piid = LID_UP_PIID },
}

local function poll_device_status(device)
    local ip, token = get_device_config(device)
    if not ip then
        log.debug("fountain: IP or token not set yet, skipping poll")
        return
    end

    local ok, response = pcall(miot.gets, device, ip, token, POLL_PROPERTIES)
    if not ok then
        log.warn("fountain: poll failed: " .. tostring(response))
        device:offline()
        return
    end

    device:online()

    if not response or not response.result then return end
    for _, entry in ipairs(response.result) do
        if entry.code == 0 then
            emit_property(device, entry.siid, entry.piid, entry.value)
        end
    end
end

local function set_property(device, siid, piid, value)
    local ip, token = get_device_config(device)
    if not ip then
        log.warn("fountain: IP or token not set, command ignored")
        return false
    end
    local ok, err = pcall(miot.set, device, ip, token, siid, piid, value)
    if not ok then
        log.warn("fountain: set failed: " .. tostring(err))
        return false
    end
    return true
end

local function call_action(device, siid, aiid)
    local ip, token = get_device_config(device)
    if not ip then
        log.warn("fountain: IP or token not set, action ignored")
        return false
    end
    local ok, err = pcall(miot.action, device, ip, token, siid, aiid, {})
    if not ok then
        log.warn("fountain: action failed: " .. tostring(err))
        return false
    end
    return true
end

local function switch_on_handler(_, device)
    if set_property(device, FOUNTAIN_SIID, POWER_PIID, true) then
        device:emit_event(capabilities.switch.switch.on())
    end
end

local function switch_off_handler(_, device)
    if set_property(device, FOUNTAIN_SIID, POWER_PIID, false) then
        device:emit_event(capabilities.switch.switch.off())
    end
end

local function set_mode_handler(_, device, command)
    local wanted = command.args.mode
    local raw = MODE_TO_MIOT[wanted]
    if raw and set_property(device, FOUNTAIN_SIID, MODE_PIID, raw) then
        device:emit_event(fountainMode.mode({ value = wanted }))
    end
end

local function set_light_handler(_, device, command)
    local wanted = command.args.light
    if set_property(device, LIGHT_SIID, LIGHT_PIID, wanted == "on") then
        device:emit_event(fountainLight.light({ value = wanted }))
    end
end

local function reset_filter_handler(_, device)
    if call_action(device, FILTER_SIID, FILTER_RESET_AIID) then
        device:emit_event(capabilities.filterState.filterLifeRemaining(100))
    end
end

local function reset_cotton_handler(_, device)
    if call_action(device, COTTON_SIID, COTTON_RESET_AIID) then
        device:emit_event(fountainCotton.cottonLife({ value = 30, unit = "d" }))
    end
end

local function reset_clean_handler(_, device)
    if call_action(device, CLEAN_SIID, CLEAN_RESET_AIID) then
        device:emit_event(fountainClean.cleanTime({ value = 7, unit = "d" }))
    end
end

local function refresh_handler(_, device)
    poll_device_status(device)
end

local function stop_polling(device)
    local timer = device:get_field(POLL_TIMER)
    if timer then
        device.thread:cancel_timer(timer)
        device:set_field(POLL_TIMER, nil)
    end
end

local function start_polling(driver, device)
    stop_polling(device)
    local interval = device.preferences.pollingInterval or DEFAULT_POLL_SECONDS
    local timer = device.thread:call_on_schedule(interval, function()
        poll_device_status(device)
    end, "fountain_poll")
    device:set_field(POLL_TIMER, timer)
end

local function device_added(_, device)
    device:emit_event(capabilities.switch.switch.off())
    device:emit_event(fountainFault.fault({ value = "noFaults" }))
    device:emit_event(fountainMode.mode({ value = "common" }))
    device:emit_event(fountainLight.light({ value = "off" }))
    device:emit_event(fountainNoWater.noWater({ value = "off" }))
    device:emit_event(fountainPumpBlocked.pumpBlocked({ value = "off" }))
    device:emit_event(fountainLidUp.lidUp({ value = "off" }))
    device:emit_event(fountainDryTime.noWaterTime({ value = 0, unit = "min" }))
    device:emit_event(fountainCotton.cottonLife({ value = 0, unit = "d" }))
    device:emit_event(fountainClean.cleanTime({ value = 0, unit = "d" }))
    device:emit_event(capabilities.filterState.filterLifeRemaining(0))
end

-- A device is pinned to the profile version that existed when it was created.
-- Repackaging the driver makes a NEW profile but does not move existing
-- devices to it, so profile edits (and the capability presentations the app
-- resolves through it) never reach a device that is already paired: the app
-- keeps rendering the old layout with no error anywhere. Moving the device
-- across is the driver's job, and this is where it happens.
--
-- Bump PROFILE_REV whenever profiles/*.yaml changes, otherwise the guard
-- below skips the migration and the edit will not show up on paired devices.
--
-- AND RENAME THE PROFILE, which is the part that is easy to get wrong.
-- try_update_metadata matches on the profile NAME. Asked to move a device to
-- the name it is already on, the platform decides nothing changed and returns
-- success without doing anything -- measured, not guessed: the call logged OK
-- while the device stayed on its old profile id through four driver restarts.
-- A newer profile of the same name is invisible to it. So a profile edit that
-- must reach paired devices needs a new name (…-v2, -v3) here, in the file's
-- own `name:` field, and in discovery.lua for newly paired devices.
--
-- The superseded profile file stays in profiles/. A device sits on its profile
-- until this migration moves it, and dropping the file it is sitting on is not
-- worth the risk for the few bytes it saves.
--
-- This is called from BOTH init and infoChanged, and that is not belt and
-- braces. Updating an installed driver does not restart it for a device that
-- is already paired: the hub sends infoChanged and `init` never fires again.
-- Hooked to init alone, the migration would only ever run for devices paired
-- after the change -- which is to say, never for the device that needs it.
local PROFILE_NAME = "mmgg-pet-waterer-wi11-v9"
local PROFILE_REV = 11

local function ensure_current_profile(device)
    if device:get_field("profile_rev") == PROFILE_REV then
        return
    end
    local ok, err = pcall(function()
        device:try_update_metadata({ profile = PROFILE_NAME })
    end)
    if ok then
        device:set_field("profile_rev", PROFILE_REV, { persist = true })
        log.info("moved the device to profile revision " .. PROFILE_REV)
    else
        log.warn("could not move the device to the current profile: " .. tostring(err))
    end
end

local function device_init(driver, device)
    device:online()
    ensure_current_profile(device)
    poll_device_status(device)
    start_polling(driver, device)
end

local function device_removed(_, device)
    stop_polling(device)
end

local function info_changed(driver, device, event, args)
    ensure_current_profile(device)

    local old = args and args.old_st_store and args.old_st_store.preferences or {}
    local new = device.preferences or {}

    if new.createDev and not old.createDev then
        discovery.create_device(driver)
    end

    if old.ipAddress ~= new.ipAddress or old.token ~= new.token then
        poll_device_status(device)
    end

    if old.pollingInterval ~= new.pollingInterval then
        start_polling(driver, device)
    end
end

local driver = Driver("mmgg-pet-waterer-wi11", {
    discovery = discovery.handle_discovery,
    lifecycle_handlers = {
        added = device_added,
        init = device_init,
        removed = device_removed,
        infoChanged = info_changed
    },
    capability_handlers = {
        [capabilities.switch.ID] = {
            [capabilities.switch.commands.on.NAME] = switch_on_handler,
            [capabilities.switch.commands.off.NAME] = switch_off_handler
        },
        [fountainMode.ID] = {
            [fountainMode.commands.setMode.NAME] = set_mode_handler
        },
        [fountainLight.ID] = {
            [fountainLight.commands.setLight.NAME] = set_light_handler
        },
        [capabilities.filterState.ID] = {
            [capabilities.filterState.commands.resetFilter.NAME] = reset_filter_handler
        },
        [fountainCotton.ID] = {
            [fountainCotton.commands.resetCotton.NAME] = reset_cotton_handler
        },
        [fountainClean.ID] = {
            [fountainClean.commands.resetClean.NAME] = reset_clean_handler
        },
        [capabilities.refresh.ID] = {
            [capabilities.refresh.commands.refresh.NAME] = refresh_handler
        }
    }
})

driver:run()
