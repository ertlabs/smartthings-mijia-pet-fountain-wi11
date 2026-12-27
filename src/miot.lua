-- miIO local protocol client for SmartThings Edge.
--
-- Speaks Xiaomi's "miIO" home protocol directly over the LAN (UDP 54321), so
-- the device is controlled locally with no Xiaomi cloud at runtime. The wire
-- format is the long-documented miIO binary packet:
--
--   offset  size  field
--   0       2     magic 0x2131
--   2       2     total packet length (header + payload)
--   4       4     unknown / reserved (0 for commands, 0xffffffff in "hello")
--   8       4     device id
--   12      4     stamp (device clock, seconds)
--   16      16    checksum: md5(header-with-token .. payload); token in "hello"
--   32      ...   AES-128-CBC encrypted JSON payload
--
--   key = md5(token), iv = md5(key .. token), PKCS#7 padding.
--
-- The MIoT property model (siid/piid/aiid + get_properties/set_properties/
-- action) rides on top of that transport.
--
-- Protocol references: python-miio and the OpenMiHome notes document the packet
-- and crypto. The SmartThings Edge adaptation was informed by the approach in
-- wonjj6768/smartthings-miot-edge-driver; this is an independent reimplementation.

local socket = require "socket"
local json = require "st.json"
local security = require "st.security"
local md5 = require "md5"

local miot = {}

local MIIO_PORT = 54321
local HEADER_LEN = 32
local PROPS_PER_BATCH = 15          -- device rejects overly large get_properties
local RECV_TIMEOUT = 5              -- seconds

-- "hello" discovery packet: magic + len 0x20, then all 0xff for the rest.
local HELLO = "\x21\x31\x00\x20" .. string.rep("\xff", 28)
local CIPHER = "aes128-cbc"

-- device:set_field keys for the per-device handshake cache.
local F_DEVICE_ID = "dev_id"
local F_TIME_OFFSET = "time_offset"
local F_MESSAGE_ID = "message_id"

----------------------------------------------------------------------
-- low-level helpers
----------------------------------------------------------------------

-- Derive (raw token, AES key, AES iv) from the 32-char hex token.
local function derive_keys(token)
    local token_bin = md5.hex_to_bin(token)
    local key = md5.sum(token_bin)
    local iv = md5.sum(key .. token_bin)
    return token_bin, key, iv
end

local function open_socket()
    local udp = assert(socket.udp(), "failed to create UDP socket")
    udp:setsockname("0.0.0.0", 0)
    udp:settimeout(RECV_TIMEOUT)
    return udp
end

-- One request/response exchange; always closes the socket.
local function exchange(ip, packet)
    local udp = open_socket()
    udp:sendto(packet, ip, MIIO_PORT)
    local reply = udp:receive()
    udp:close()
    if not reply then error("no response from device") end
    return reply
end

local function forget_handshake(device)
    device:set_field(F_DEVICE_ID, nil)
    device:set_field(F_TIME_OFFSET, nil)
end

-- Rolling 1..9999 request id.
local function next_id(device)
    local id = ((device:get_field(F_MESSAGE_ID) or 0) % 9999) + 1
    device:set_field(F_MESSAGE_ID, id)
    return id
end

-- Raise if a set/action reply did not report code 0.
local function check_ok(response)
    local result = response and response.result
    local status = type(result) == "table" and (result[1] or result) or nil
    if not status or status.code ~= 0 then
        error("MIoT command failed: " .. tostring(status and status.code or "nil"))
    end
    return response
end

----------------------------------------------------------------------
-- handshake
----------------------------------------------------------------------

-- Send "hello", read back the device id and clock, and compute the offset
-- between our clock and the device's so later packets carry a valid stamp.
local function handshake(ip)
    local reply = exchange(ip, HELLO)
    local device_id = string.unpack(">I4", reply:sub(9, 12))
    local device_time = string.unpack(">I4", reply:sub(13, 16))
    return device_id, os.time() - device_time
end

-- Make sure the device id / time offset are cached, refreshing if asked.
local function ensure_handshake(device, ip, force)
    if force or device:get_field(F_DEVICE_ID) == nil then
        local ok, id, offset = pcall(handshake, ip)
        if not ok then
            forget_handshake(device)
            error("handshake failed: " .. tostring(id))
        end
        device:set_field(F_DEVICE_ID, id)
        device:set_field(F_TIME_OFFSET, offset)
    end
end

----------------------------------------------------------------------
-- framing
----------------------------------------------------------------------

-- Build a full encrypted miIO packet for `method`/`params`.
-- Returns the packet plus the key/iv so the reply can be decrypted.
local function build_packet(device, token, method, params)
    local payload = json.encode({
        id = next_id(device),
        method = method,
        params = params or {}
    }) .. "\x00"

    local token_bin, key, iv = derive_keys(token)
    local encrypted = security.encrypt_bytes(payload, key, { cipher = CIPHER, iv = iv, padding = true })

    local device_id = device:get_field(F_DEVICE_ID)
    local stamp = os.time() - device:get_field(F_TIME_OFFSET)
    local total_len = HEADER_LEN + #encrypted

    -- Header with the token sitting in the checksum slot, then replace that
    -- slot with md5(header .. payload).
    local header = string.pack(">c2 I2 I4 I4 I4", "\x21\x31", total_len, 0, device_id, stamp) .. token_bin
    local checksum = md5.sum(header .. encrypted)
    header = header:sub(1, 16) .. checksum

    return header .. encrypted, key, iv
end

-- Send one command and decode the JSON reply.
local function do_request(device, ip, token, method, params, force_handshake)
    ensure_handshake(device, ip, force_handshake)

    local packet, key, iv = build_packet(device, token, method, params)
    local reply = exchange(ip, packet)

    local body = reply:sub(HEADER_LEN + 1)
    local decrypted = security.decrypt_bytes(body, key, { cipher = CIPHER, iv = iv, padding = true })
    return json.decode(decrypted)
end

-- Send a command; on any failure drop the handshake cache and try once more.
local function request(device, ip, token, method, params)
    local ok, response = pcall(do_request, device, ip, token, method, params, false)
    if ok then return response end
    forget_handshake(device)
    return do_request(device, ip, token, method, params, true)
end

----------------------------------------------------------------------
-- public API
----------------------------------------------------------------------

-- Read one property.
function miot.get(device, ip, token, siid, piid)
    return request(device, ip, token, "get_properties", {
        { did = string.format("prop.%d.%d", siid, piid), siid = siid, piid = piid }
    })
end

-- Write one property.
function miot.set(device, ip, token, siid, piid, value)
    local response = request(device, ip, token, "set_properties", {
        { did = string.format("set.%d.%d", siid, piid), siid = siid, piid = piid, value = value }
    })
    return check_ok(response)
end

-- Read many properties, split into device-sized batches and recombined.
-- `properties` is a list of { siid, piid[, did] }.
function miot.gets(device, ip, token, properties)
    local merged = {}
    local carrier

    for first = 1, #properties, PROPS_PER_BATCH do
        local last = math.min(first + PROPS_PER_BATCH - 1, #properties)
        local batch = {}
        for i = first, last do
            local p = properties[i]
            batch[#batch + 1] = {
                did = p.did or string.format("prop.%d.%d", p.siid, p.piid),
                siid = p.siid,
                piid = p.piid
            }
        end

        local response = request(device, ip, token, "get_properties", batch)
        if not response or not response.result then
            return response
        end

        carrier = carrier or response
        for _, entry in ipairs(response.result) do
            merged[#merged + 1] = entry
        end
    end

    carrier = carrier or { result = {} }
    carrier.result = merged
    return carrier
end

-- Invoke an action.
function miot.action(device, ip, token, siid, aiid, params)
    local args = params or {}
    setmetatable(args, json.array_mt)   -- force a JSON array, even when empty
    local response = request(device, ip, token, "action", {
        did = string.format("call.%d.%d", siid, aiid),
        siid = siid,
        aiid = aiid,
        ["in"] = args
    })
    return check_ok(response)
end

-- Escape hatch for any other miIO method.
function miot.cmd(device, ip, token, method, params)
    return request(device, ip, token, method, params)
end

return miot
