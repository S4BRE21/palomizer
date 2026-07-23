-- kit sync over chat. c++ signs it.
-- first version used | as a delimter. chat stripped it. spent an hour "debugging" hmac

local SOH = string.char(1)
local TAG = "POMKIT1"
local SEP = ";"
local CHAT_GLOBAL = 1
local JOIN_DELAY_MS = 8000
local RETRY_DELAY_MS = 2500
local KIT_WAIT_MS = 15000
local KIT_POLL_MS = 250
local REQ_MAX = 5
local SIGN_POLL_MS = 150
local SIGN_POLL_MAX = 200 -- wait for sign_out
local SIGN_POLL_ABS_MAX = 4000 -- give up eventually
local VERIFY_POLL_MS = 100
local VERIFY_POLL_MAX = 50
local VERBOSE = false
-- same-machine dedicated: AMP Wine + client Proton both map Z: -> /
local SHARED_REPLY = "Z:/tmp/PalOMizer_kit_last_reply.txt"

local _role = "client"
local _mod_dir = nil
local _hooked = false
local _synced = false
local _last_kit_seed = nil
local _pending_nonce = nil
local _pending_nonces = {}
local _req_attempts = 0
local _kit_sync = true
local _req_armed = false
local _join_hooked = false
local _resync_token = 0
local _kit_wait_token = 0
local arm_client
local on_packet
local _sign_queue = {}
local _sign_busy = false
local _sign_active_nonce = nil
local _verify_waiting = false
local _verify_key = nil

local function log(msg)
    local line = string.format("[PalOMizer] %s", tostring(msg))
    print(line .. "\n")
    if VERBOSE and _mod_dir then
        pcall(function()
            local f = io.open(_mod_dir .. "kit_lua_verbose.log", "a")
            if f then
                f:write(line .. "\n")
                f:flush()
                f:close()
            end
        end)
    end
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    if data then
        data = data:gsub("\r\n", "\n"):gsub("\r", "\n")
    end
    return data
end

local function write_file(path, data)
    local f = io.open(path, "wb")
    if not f then return false end
    f:write(tostring(data or ""))
    f:close()
    return true
end

local function write_kit_reply(line)
    if not line or line == "" then return end
    local body = line .. "\n"
    write_file(bridge_path("kit_last_reply.txt"), body)
    -- shared path both AMP wine + client Proton can see (Z: -> /)
    write_file(SHARED_REPLY, body)
end

local function reply_candidate_paths()
    return {
        bridge_path("kit_last_reply.txt"),
        SHARED_REPLY,
        "Z:/tmp/PalOMizer_kit_last_reply.txt",
        "/tmp/PalOMizer_kit_last_reply.txt",
    }
end

local function poll_reply_file(nonce)
    if not nonce then return nil end
    local want = "n=" .. tostring(nonce)
    for _, p in ipairs(reply_candidate_paths()) do
        local raw = read_file(p)
        if raw and raw:find(TAG, 1, true) and raw:find(want, 1, true) then
            local line = raw:match("([^\n]+)")
            if line then return line, p end
        end
    end
    return nil
end

local function ends_with_sep(p)
    return p:sub(-1) == "/" or p:sub(-1) == "\\"
end

local function with_sep(p)
    if ends_with_sep(p) then return p end
    return p .. "/"
end

local function resolve_mod_dir()
    -- this script lives in PalOMizer/Scripts/
    local src = debug.getinfo(1, "S").source
    if type(src) == "string" and src:sub(1, 1) == "@" then
        src = src:sub(2)
    else
        src = tostring(src or "")
    end
    local scripts = src:match("^(.*[/\\])") or ""
    local mod = scripts:gsub("[/\\]Scripts[/\\]?$", "")
    mod = mod:gsub("[/\\]$", "")
    if mod == "" then
        mod = ".."
    end
    return with_sep(mod)
end

local function bridge_path(name)
    return _mod_dir .. name
end

local function parse_ini(ini)
    -- default joiner. host sets role=server
    local role = "client"
    local kit = true
    local verbose = false
    if not ini then return role, kit, verbose end
    local r = ini:match("role%s*=%s*([%w_%-]+)")
    if r then role = r:lower() end
    local k = ini:match("kit_sync%s*=%s*([%w]+)")
    if k then
        k = k:lower()
        kit = (k == "1" or k == "true" or k == "yes" or k == "on")
    end
    local v = ini:match("kit_lua_verbose%s*=%s*([%w]+)")
    if v then
        v = v:lower()
        verbose = (v == "1" or v == "true" or v == "yes" or v == "on")
    end
    return role, kit, verbose
end

local function is_host()
    if _role == "client" then return false end
    if _role == "server" or _role == "host" or _role == "authority" or _role == "dedicated" then
        return true
    end
    -- unknown = client
    return false
end

local function remember_nonce(nonce)
    _pending_nonce = nonce
    _pending_nonces[tostring(nonce)] = true
    local n = 0
    for _ in pairs(_pending_nonces) do n = n + 1 end
    -- FIX: Increased from 8 to 16 for high-latency networks
    if n > 16 then
        -- drop oldest
        _pending_nonces = { [tostring(nonce)] = true }
    end
end

local function nonce_ok(nonce)
    if not nonce then return false end
    return _pending_nonces[tostring(nonce)] == true
end

local function encode_req(nonce)
    return SOH .. TAG .. SEP .. "REQ" .. SEP .. "v=2" .. SEP .. "n=" .. tostring(nonce)
end

local function decode(msg)
    if type(msg) ~= "string" then return nil end
    while #msg > 0 and msg:byte(1) < 32 do
        msg = msg:sub(2)
    end
    local body = msg:match("^" .. TAG .. "[;|](.+)$")
    if not body then return nil end
    body = body:gsub("|", ";")
    if body:sub(1, 3) == "REQ" then
        local n = body:match("n=([%w%-]+)")
        return { kind = "req", nonce = n }
    end
    if body:sub(1, 3) == "KIT" then
        local seed = tonumber(body:match("seed=(%-?%d+)"))
        local n = body:match("n=([%w%-]+)")
        local mac = body:match("mac=([0-9a-fA-F]+)")
        local ver = body:match("v=(%d+)")
        if seed and n and mac and ver == "2" then
            return { kind = "kit", seed = seed, nonce = n, mac = mac }
        end
        -- junk packet
        return { kind = "kit_reject", seed = seed }
    end
    return nil
end

local function cm_to_string(v)
    if v == nil then return "" end
    if type(v) == "string" then return v end
    local ok, s = pcall(function() return v:ToString() end)
    if ok and type(s) == "string" then return s end
    return tostring(v)
end

local function parse_chat_param(ChatMessageParam)
    local ok, msg = pcall(function()
        local cm = ChatMessageParam:get()
        return cm_to_string(cm.Message)
    end)
    if not ok then return nil end
    return msg
end

local function try_call(obj, method, ...)
    if not obj or not obj:IsValid() then return false end
    if not obj[method] then return false end
    local args = { ... }
    local ok = pcall(function()
        obj[method](obj, table.unpack(args))
    end)
    return ok
end

local function build_chat_struct(text)
    return {
        Category = CHAT_GLOBAL,
        Sender = "PW",
        Message = text,
    }
end

local function send_chat_text(text)
    local ok = false
    if VERBOSE then
        log("send_chat_text ENTER msg=" .. tostring(text))
    end
    pcall(function()
        local gs = FindFirstOf("PalGameStateInGame")
        if VERBOSE then
            log("send_chat_text gs=" .. tostring(gs ~= nil) .. " valid=" .. tostring(gs and gs:IsValid()))
        end
        if gs and gs:IsValid() then
            ok = try_call(gs, "BroadcastChatMessage", build_chat_struct(text))
            if VERBOSE then
                log("send_chat_text BroadcastChatMessage returned ok=" .. tostring(ok))
            end
        else
            if VERBOSE then
                log("send_chat_text SKIP no valid PalGameStateInGame")
            end
        end
    end)
    if VERBOSE then
        log("send_chat_text LEAVE ok=" .. tostring(ok))
    end
    return ok
end

local function request_signed_kit(nonce, on_done)
    local function done()
        if on_done then on_done() end
    end
    if not nonce or nonce == "" then
        log("sign skip: empty nonce")
        done()
        return
    end
    local req_path = bridge_path("kit_sign_req.txt")
    local out_path = bridge_path("kit_sign_out.txt")
    pcall(function() os.remove(out_path) end)
    if not write_file(req_path, "n=" .. tostring(nonce) .. "\n") then
        log("sign_req write FAIL n=" .. tostring(nonce) .. " path=" .. req_path)
        done()
        return
    end
    log("sign_req n=" .. tostring(nonce) .. " path=" .. req_path)

    local tries = 0
    local unheld_tries = 0
    local function poll()
        tries = tries + 1
        local raw = read_file(out_path)
        local line = nil
        if raw and raw:find(TAG, 1, true) then
            line = raw:match("([^\n]+)")
            pcall(function() os.remove(out_path) end)
        end
        if line then
            write_kit_reply(line)
            local text = SOH .. line
            local ok = send_chat_text(text)
            log(ok and ("sent signed KIT " .. line:sub(1, 72)) or "sent signed KIT failed")
            done()
            return
        end

        -- seed not ready yet, keep waiting
        local req_body = read_file(req_path)
        local held = false
        if req_body and req_body ~= "" then
            local n = req_body:match("n=([%w%-]+)")
            held = (tostring(n) == tostring(nonce))
        end

        if held then
            if tries % 40 == 0 then
                log("sign_out waiting for seed n=" .. tostring(nonce) .. " try=" .. tostring(tries))
            end
            if tries < SIGN_POLL_ABS_MAX then
                ExecuteWithDelay(SIGN_POLL_MS, poll)
            else
                log("sign_out hard timeout (seed never ready) n=" .. tostring(nonce))
                done()
            end
            return
        end

        -- req file gone, maybe still writing sign_out
        unheld_tries = unheld_tries + 1
        if unheld_tries < SIGN_POLL_MAX then
            if unheld_tries % 20 == 0 then
                log("sign_out still waiting n=" .. tostring(nonce) .. " try=" .. tostring(unheld_tries))
            end
            ExecuteWithDelay(SIGN_POLL_MS, poll)
        else
            log("sign_out timeout n=" .. tostring(nonce))
            done()
        end
    end
    ExecuteWithDelay(SIGN_POLL_MS, poll)
end

local function enqueue_signed_kit(nonce)
    if not nonce or nonce == "" then return end
    nonce = tostring(nonce)
    if _sign_active_nonce == nonce then
        log("sign queue skip duplicate active n=" .. nonce)
        return
    end
    for _, n in ipairs(_sign_queue) do
        if n == nonce then
            log("sign queue skip duplicate queued n=" .. nonce)
            return
        end
    end
    table.insert(_sign_queue, nonce)
    log("sign queue add n=" .. nonce .. " depth=" .. tostring(#_sign_queue))

    local function pump()
        if _sign_busy then return end
        local next_n = table.remove(_sign_queue, 1)
        if not next_n then return end
        _sign_busy = true
        _sign_active_nonce = next_n
        log("sign queue start n=" .. next_n)
        request_signed_kit(next_n, function()
            _sign_busy = false
            _sign_active_nonce = nil
            pump()
        end)
    end
    pump()
end

local function write_verify_in(seed, nonce, mac)
    local path = bridge_path("kit_verify_in.txt")
    local body = string.format("seed=%d\nn=%s\nmac=%s\n", seed, tostring(nonce), tostring(mac))
    local ok = write_file(path, body)
    log(ok and ("wrote verify_in path=" .. path) or ("verify_in write FAIL path=" .. path))
    return ok
end

-- wait for c++. clear old ok/fail BEFORE writing verify_in, not after
local function wait_cpp_verify(seed, key)
    local tries = 0
    local function finish_wait()
        if _verify_key == key then
            _verify_waiting = false
            _verify_key = nil
        end
    end
    local function poll()
        tries = tries + 1
        local ok_body = read_file(bridge_path("kit_verify_ok.txt"))
        if ok_body and ok_body ~= "" then
            pcall(function() os.remove(bridge_path("kit_verify_ok.txt")) end)
            _synced = true
            _last_kit_seed = seed
            finish_wait()
            log("KIT cpp verify ok seed=" .. tostring(seed))
            return
        end
        local fail_body = read_file(bridge_path("kit_verify_fail.txt"))
        if fail_body and fail_body ~= "" then
            pcall(function() os.remove(bridge_path("kit_verify_fail.txt")) end)
            -- bad verify, can retry
            _synced = false
            -- FIX: Do NOT reset _req_attempts on verify failure; only increment on new request
            _pending_nonce = nil
            _pending_nonces = {}
            _req_armed = false
            finish_wait()
            log("KIT cpp verify FAIL seed=" .. tostring(seed) .. " (will allow re-REQ attempt=" .. tostring(_req_attempts) .. ")")
            arm_client()
            return
        end
        if tries < VERIFY_POLL_MAX then
            ExecuteWithDelay(VERIFY_POLL_MS, poll)
        else
            _synced = false
            -- FIX: Do NOT reset _req_attempts on timeout; preserve the attempt counter
            _pending_nonce = nil
            _pending_nonces = {}
            _req_armed = false
            finish_wait()
            log("KIT cpp verify timeout seed=" .. tostring(seed) .. " (will allow re-REQ attempt=" .. tostring(_req_attempts) .. ")")
            arm_client()
        end
    end
    ExecuteWithDelay(VERIFY_POLL_MS, poll)
end

local function send_req()
    local nonce = tostring(math.floor(os.clock() * 1000000) % 100000000)
    local text = encode_req(nonce)
    local ok = false
    pcall(function()
        local ps = FindFirstOf("PalPlayerState")
        if not ps or not ps:IsValid() then return end
        if FText then
            ok = try_call(ps, "EnterChat", FText(text), CHAT_GLOBAL)
        else
            ok = try_call(ps, "EnterChat", text, CHAT_GLOBAL)
        end
    end)
    if ok then
        remember_nonce(nonce)
        log("sent REQ n=" .. nonce .. " attempt=" .. tostring(_req_attempts + 1))
    else
        log("sent REQ failed (not counted)")
    end
    return ok
end

local function clear_pending_req()
    _pending_nonce = nil
    _pending_nonces = {}
    _req_armed = false
end

local function start_kit_wait(resync_token, nonce)
    _kit_wait_token = _kit_wait_token + 1
    local wait_token = _kit_wait_token
    local waited = 0
    local function tick()
        if wait_token ~= _kit_wait_token then return end
        if resync_token ~= _resync_token then return end
        if _synced then return end
        if _verify_waiting then
            ExecuteWithDelay(KIT_POLL_MS, tick)
            return
        end

        local line, path = poll_reply_file(nonce)
        if line then
            log("KIT via reply_file path=" .. tostring(path) .. " n=" .. tostring(nonce))
            on_packet(decode(line), "reply_file", line)
            if _synced or _verify_waiting then return end
        end

        waited = waited + KIT_POLL_MS
        if waited >= KIT_WAIT_MS then
            log("KIT wait timeout n=" .. tostring(nonce) .. " attempt=" .. tostring(_req_attempts)
                .. "/" .. tostring(REQ_MAX))
            clear_pending_req()
            if _req_attempts < REQ_MAX and not _synced then
                arm_client()
            else
                log("KIT give up after " .. tostring(_req_attempts) .. " REQ")
            end
            return
        end
        ExecuteWithDelay(KIT_POLL_MS, tick)
    end
    ExecuteWithDelay(KIT_POLL_MS, tick)
end

on_packet = function(pkt, via, raw)
    if not pkt then
        if raw and raw:find(TAG, 1, true) then
            log("undecoded via " .. via .. " raw=" .. tostring(raw):sub(1, 80))
        end
        return
    end
    if pkt.kind == "req" then
        if not is_host() then return end
        if not pkt.nonce then
            log("REQ via " .. via .. " missing nonce (ignored)")
            return
        end
        log("REQ via " .. via .. " n=" .. tostring(pkt.nonce) .. " -> sign")
        enqueue_signed_kit(pkt.nonce)
        return
    end
    if pkt.kind == "kit_reject" then
        log("KIT unsigned/v1 rejected via " .. via .. " seed=" .. tostring(pkt.seed))
        return
    end
    if pkt.kind == "kit" then
        -- FIX: Corrected logic - only ignore if truly a host (client should process all kits)
        if is_host() then
            log("KIT echo seed=" .. tostring(pkt.seed) .. " (host ignore)")
            return
        end
        if not nonce_ok(pkt.nonce) then
            log("KIT nonce mismatch got=" .. tostring(pkt.nonce) .. " pending=" .. tostring(_pending_nonce))
            return
        end
        if _synced and _last_kit_seed == pkt.seed then
            return
        end
        local key = tostring(pkt.seed) .. ":" .. tostring(pkt.nonce)
        -- same kit can arrive twice
        if _verify_waiting and _verify_key == key then
            if VERBOSE then
                log("KIT via " .. via .. " seed=" .. tostring(pkt.seed) .. " (verify already in flight)")
            end
            return
        end
        if _verify_waiting then
            log("KIT via " .. via .. " seed=" .. tostring(pkt.seed) .. " (busy verify " .. tostring(_verify_key) .. "; ignore)")
            return
        end
        -- FIX: Clear old files BEFORE setting _verify_waiting flag to prevent race condition
        pcall(function() os.remove(bridge_path("kit_verify_ok.txt")) end)
        pcall(function() os.remove(bridge_path("kit_verify_fail.txt")) end)
        _verify_waiting = true
        _verify_key = key
        if write_verify_in(pkt.seed, pkt.nonce, pkt.mac) then
            log("KIT via " .. via .. " seed=" .. tostring(pkt.seed) .. " -> verify_in (await cpp HMAC)")
            wait_cpp_verify(pkt.seed, key)
        else
            _verify_waiting = false
            _verify_key = nil
            log("KIT verify_in write FAIL seed=" .. tostring(pkt.seed))
        end
    end
end

arm_client = function()
    if is_host() then return end
    if _synced or _req_armed then return end
    if _req_attempts >= REQ_MAX then
        log("REQ max reached (" .. tostring(REQ_MAX) .. ")")
        return
    end
    _req_armed = true
    local token = _resync_token
    local delay = (_req_attempts == 0) and JOIN_DELAY_MS or RETRY_DELAY_MS
    ExecuteWithDelay(delay, function()
        if token ~= _resync_token then
            _req_armed = false
            return
        end
        if _synced then
            _req_armed = false
            return
        end
        if _req_attempts >= REQ_MAX then
            _req_armed = false
            return
        end
        if send_req() then
            _req_attempts = _req_attempts + 1
            _req_armed = false
            start_kit_wait(token, _pending_nonce)
        else
            _req_armed = false
            ExecuteWithDelay(RETRY_DELAY_MS, function()
                if token ~= _resync_token then return end
                if _synced or _req_attempts >= REQ_MAX then return end
                arm_client()
            end)
        end
    end)
end

-- arm on join; retries handled by KIT wait timeout
local function reset_and_req(reason)
    if is_host() then return end
    if _synced then return end
    if _req_attempts > 0 or _pending_nonce or _req_armed or _verify_waiting then
        log("resync skip " .. tostring(reason) .. " (REQ already in flight/done)")
        return
    end
    _resync_token = _resync_token + 1
    local token = _resync_token
    log("resync " .. tostring(reason) .. " (REQ arm)")
    _req_armed = false
    ExecuteWithDelay(500, function()
        if token ~= _resync_token then return end
        arm_client()
    end)
end

local function hook_join()
    if _join_hooked then return end
    _join_hooked = true
    pcall(function()
        RegisterHook("/Script/Engine.PlayerController:ClientRestart", function()
            reset_and_req("ClientRestart")
        end)
    end)
    pcall(function()
        NotifyOnNewObject("/Script/Pal.PalPlayerCharacter", function()
            reset_and_req("PalPlayerCharacter")
        end)
    end)
end

local function hook_chat()
    if _hooked then return end
    _hooked = true
    pcall(function()
        RegisterHook("/Script/Pal.PalGameStateInGame:BroadcastChatMessage", function(_, ChatMessageParam)
            local msg = parse_chat_param(ChatMessageParam)
            if msg == nil then
                log("hook BroadcastChatMessage parse FAIL")
            elseif msg:find(TAG, 1, true) or VERBOSE then
                local preview = tostring(msg or "")
                if #preview > 120 then preview = preview:sub(1, 120) .. "..." end
                log("hook BroadcastChatMessage len=" .. tostring(#preview) .. " preview=" .. preview)
            end
            on_packet(decode(msg), "BroadcastChatMessage", msg)
        end)
    end)
    pcall(function()
        RegisterHook("/Script/Pal.PalPlayerState:EnterChat", function(_, Msg, _)
            local text = nil
            pcall(function()
                if type(Msg) == "string" then
                    text = Msg
                elseif Msg and Msg.get then
                    text = cm_to_string(Msg:get())
                elseif Msg and Msg.ToString then
                    text = Msg:ToString()
                end
            end)
            on_packet(decode(text), "EnterChat", text)
        end)
    end)
    log("hooks armed")
end

local function boot()
    _mod_dir = with_sep(resolve_mod_dir())
    package.path = _mod_dir .. "Scripts/?.lua;"
        .. _mod_dir .. "../shared/UEHelpers/?.lua;"
        .. _mod_dir .. "../shared/?.lua;"
        .. package.path

    local ok_set, settings_or_err = pcall(require, "settings")
    if ok_set and type(settings_or_err) == "table" and type(settings_or_err.start) == "function" then
        pcall(settings_or_err.start, _mod_dir)
    else
        log("settings load failed: " .. tostring(settings_or_err))
    end

    local ini = read_file(_mod_dir .. "palomizer.ini")
    local verbose
    _role, _kit_sync, verbose = parse_ini(ini)
    VERBOSE = verbose and true or false
    if not _kit_sync then
        log("kit_sync=false; kit idle (F7 settings still active)")
        return
    end
    log("boot role=" .. tostring(_role) .. " proto=v2+HMAC verbose=" .. tostring(VERBOSE)
        .. " req_max=" .. tostring(REQ_MAX))
    if _role == "client" then
        pcall(function() os.remove(bridge_path("kit_client_seed.txt")) end)
        log("cleared stale kit_client_seed.txt")
    end
    hook_chat()
    hook_join()
    if _role == "client" then
        log("client mode; will REQ (chat + /tmp reply fallback)")
        arm_client()
    else
        log("host mode (signs KIT in C++; writes /tmp reply)")
    end
end

boot()
