local UEHelpers = require("UEHelpers")

local M = {}

local MOD_DIR = nil
local State = {}
local Defaults = {}
local StatusMsg = "Set before creating a world. New world to apply."
local SaveBanner = nil
local Cursor = 1
local Open = false
local SettingsLocked = false
local SeenTitle = false
local SliderBusy = false
local SeedTyping = false
local SeedTypingBuffer = ""

local VIS_SELFHIT = 4
local VIS_HIDDEN = 2

local PANEL_W = 560
local PANEL_H = 700
local SCROLL_H = 470
local SECTION_H = 36
local BOOL_H = 52
local VALUE_H = 38
local SLIDER_H = 56
local ACTION_H = 40
local FONT_TITLE = 18
local FONT_LABEL = 13
local FONT_DESC = 11
local FONT_VALUE = 13

local Panel = {
    widget = nil,
    border = nil,
    title = nil,
    tip = nil,
    scroll = nil,
    hint = nil,
    hint_text = nil,
    row_widgets = {},
    row_layout = {},
    content_h = 0,
}

local PAL = {}

local function log(msg)
    print(string.format("[PalOMizer][Settings] %s\n", tostring(msg)))
end

local function clamp(v, lo, hi)
    v = tonumber(v) or lo
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function bool_str(v)
    return v and "true" or "false"
end

local function parse_bool(val, fallback)
    val = tostring(val or ""):lower()
    if val == "1" or val == "true" or val == "yes" or val == "on" then return true end
    if val == "0" or val == "false" or val == "no" or val == "off" then return false end
    return fallback
end

local function FLinearColor(R, G, B, A)
    return { R = R, G = G, B = B, A = A }
end

local function FSlateColor(R, G, B, A)
    return { SpecifiedColor = FLinearColor(R, G, B, A), ColorUseRule = 0 }
end

local function init_palette()
    if PAL.BG then return end
    PAL.BG = FLinearColor(0.113, 0.113, 0.113, 0.98)
    PAL.BTN = FLinearColor(0.22, 0.24, 0.26, 1.0)
    PAL.BTN_DIM = FLinearColor(0.14, 0.14, 0.14, 1.0)
    PAL.BTN_ACTIVE = FLinearColor(0.161, 0.671, 0.886, 0.35)
    PAL.LINE = FLinearColor(0.161, 0.671, 0.886, 0.55)
    PAL.TITLE = FSlateColor(0.95, 0.96, 0.98, 1.0)
    PAL.LABEL = FSlateColor(0.95, 0.96, 0.98, 1.0)
    PAL.DESC = FSlateColor(0.55, 0.58, 0.62, 1.0)
    PAL.ACCENT = FSlateColor(0.161, 0.671, 0.886, 1.0)
    PAL.MUTED = FSlateColor(0.70, 0.72, 0.75, 1.0)
    PAL.ON_BG = FLinearColor(0.10, 0.38, 0.16, 1.0)
    PAL.OFF_BG = FLinearColor(0.42, 0.12, 0.12, 1.0)
    PAL.ON_TEXT = FSlateColor(0.45, 0.95, 0.50, 1.0)
    PAL.OFF_TEXT = FSlateColor(0.95, 0.45, 0.45, 1.0)
    PAL.SAVED = FSlateColor(0.35, 0.95, 0.45, 1.0)
    PAL.BTN_SAVE = FLinearColor(0.12, 0.28, 0.14, 1.0)
end

local function default_state()
    return {
        role = "client",
        ranch_drops = false,
        kit_sync = true,
        seed = 0,
        pool_mode = "all",
        min_level = 1,
        max_level = 80,
        spawner_enabled = false,
        work_roll = true,
        exclude_boss = true,
        exclude_tower_boss = true,
        apply_ready_sec = 15,
        rank1 = 32,
        rank2 = 25,
        rank3 = 19,
        rank4 = 13,
        rank5 = 8,
        rank6 = 1,
        rank7 = 1,
        rank8 = 1,
        -- how many jobs (1..7); 6/7 kept very rare
        jobs1 = 26,
        jobs2 = 23,
        jobs3 = 20,
        jobs4 = 16,
        jobs5 = 13,
        jobs6 = 1,
        jobs7 = 1,
        debug = false,
        trace_log = false,
    }
end

local function copy_state(src)
    local out = {}
    for k, v in pairs(src) do out[k] = v end
    return out
end

local function is_rank_key(key)
    return type(key) == "string" and key:match("^rank[1-8]$") ~= nil
end

local function is_jobs_key(key)
    return type(key) == "string" and key:match("^jobs[1-7]$") ~= nil
end

local function weight_index(key, prefix)
    return tonumber((tostring(key)):match("^" .. prefix .. "(%d+)$"))
end

local function weight_sum(prefix, n)
    local s = 0
    for i = 1, n do
        s = s + math.floor(tonumber(State[prefix .. i]) or 0)
    end
    return s
end

local function normalize_weights_to_100(prefix, n)
    local raw = {}
    local total = 0
    for i = 1, n do
        raw[i] = math.max(0, math.floor(tonumber(State[prefix .. i]) or 0))
        total = total + raw[i]
    end
    if total <= 0 then
        for i = 1, n do State[prefix .. i] = Defaults[prefix .. i] end
        return
    end
    if total == 100 then
        for i = 1, n do State[prefix .. i] = raw[i] end
        return
    end
    local out = {}
    local fracs = {}
    local allocated = 0
    for i = 1, n do
        local exact = raw[i] * 100 / total
        out[i] = math.floor(exact)
        fracs[i] = { i = i, frac = exact - out[i] }
        allocated = allocated + out[i]
    end
    table.sort(fracs, function(a, b)
        if a.frac ~= b.frac then return a.frac > b.frac end
        return a.i < b.i
    end)
    local need = 100 - allocated
    for k = 1, need do
        out[fracs[k].i] = out[fracs[k].i] + 1
    end
    for i = 1, n do State[prefix .. i] = out[i] end
end

local function nudge_weight_percent(prefix, n, label, key, delta)
    local idx = weight_index(key, prefix)
    if not idx or delta == 0 then return end
    normalize_weights_to_100(prefix, n)
    local cur = State[key]
    if delta > 0 then
        local room = 100 - cur
        local others = 0
        for i = 1, n do
            if i ~= idx then others = others + State[prefix .. i] end
        end
        local take = math.min(delta, room, others)
        if take <= 0 then
            StatusMsg = label .. " " .. idx .. " already at max vs others"
            return
        end
        local pool = {}
        local pool_sum = 0
        for i = 1, n do
            if i ~= idx then
                pool[i] = State[prefix .. i]
                pool_sum = pool_sum + pool[i]
            end
        end
        local removed = 0
        local rem = {}
        for i = 1, n do
            if i ~= idx then
                local exact = take * pool[i] / pool_sum
                local nn = math.floor(exact)
                rem[#rem + 1] = { i = i, frac = exact - nn }
                State[prefix .. i] = pool[i] - nn
                removed = removed + nn
            end
        end
        table.sort(rem, function(a, b)
            if a.frac ~= b.frac then return a.frac > b.frac end
            return a.i < b.i
        end)
        local left = take - removed
        for k = 1, left do
            local i = rem[k].i
            if State[prefix .. i] > 0 then
                State[prefix .. i] = State[prefix .. i] - 1
            else
                for j = 1, n do
                    if j ~= idx and State[prefix .. j] > 0 then
                        State[prefix .. j] = State[prefix .. j] - 1
                        break
                    end
                end
            end
        end
        State[key] = cur + take
    else
        local give = math.min(-delta, cur)
        if give <= 0 then
            StatusMsg = label .. " " .. idx .. " already 0"
            return
        end
        State[key] = cur - give
        local pool = {}
        local pool_sum = 0
        local others_n = 0
        for i = 1, n do
            if i ~= idx then
                pool[i] = State[prefix .. i]
                pool_sum = pool_sum + pool[i]
                others_n = others_n + 1
            end
        end
        if pool_sum <= 0 then
            local base = math.floor(give / others_n)
            local left = give - base * others_n
            for i = 1, n do
                if i ~= idx then State[prefix .. i] = base end
            end
            for i = 1, n do
                if left <= 0 then break end
                if i ~= idx then
                    State[prefix .. i] = State[prefix .. i] + 1
                    left = left - 1
                end
            end
        else
            local added = 0
            local rem = {}
            for i = 1, n do
                if i ~= idx then
                    local exact = give * pool[i] / pool_sum
                    local nn = math.floor(exact)
                    rem[#rem + 1] = { i = i, frac = exact - nn }
                    State[prefix .. i] = pool[i] + nn
                    added = added + nn
                end
            end
            table.sort(rem, function(a, b)
                if a.frac ~= b.frac then return a.frac > b.frac end
                return a.i < b.i
            end)
            local left = give - added
            for k = 1, left do
                local i = rem[((k - 1) % #rem) + 1].i
                State[prefix .. i] = State[prefix .. i] + 1
            end
        end
    end
    local s = weight_sum(prefix, n)
    if s ~= 100 then
        local drift = 100 - s
        State[key] = math.max(0, math.min(100, State[key] + drift))
        if weight_sum(prefix, n) ~= 100 then normalize_weights_to_100(prefix, n) end
    end
    StatusMsg = string.format("%s %d = %d  (total %d)", label, idx, State[key], weight_sum(prefix, n))
end

local function nudge_rank_percent(key, delta)
    nudge_weight_percent("rank", 8, "Job level", key, delta)
end

local function nudge_jobs_percent(key, delta)
    nudge_weight_percent("jobs", 7, "Jobs x", key, delta)
end

local function nudge_slider_key(key, delta)
    if is_rank_key(key) then
        nudge_rank_percent(key, delta)
    elseif is_jobs_key(key) then
        nudge_jobs_percent(key, delta)
    end
end

local function ini_path()
    return (MOD_DIR or "") .. "palomizer.ini"
end

local function load_from_disk()
    State = copy_state(Defaults)
    local f = io.open(ini_path(), "r")
    if not f then
        StatusMsg = "Using defaults (no ini yet)"
        return false
    end
    local n = 0
    for line in f:lines() do
        line = line:gsub("%s+#.*$", ""):match("^%s*(.-)%s*$") or ""
        if line ~= "" and not line:match("^#") and not line:match("^;") then
            local key, val = line:match("^([%w_]+)%s*=%s*(.+)$")
            if key and val then
                val = val:match("^%s*(.-)%s*$")
                if key == "rank_weights" then
                    local i = 1
                    for part in tostring(val):gmatch("[^,]+") do
                        if i <= 8 then
                            local num = tonumber((part:match("^%s*(.-)%s*$")))
                            if num then
                                State["rank" .. i] = math.floor(num)
                                n = n + 1
                            end
                            i = i + 1
                        end
                    end
                elseif key == "job_count_weights" then
                    local i = 1
                    for part in tostring(val):gmatch("[^,]+") do
                        if i <= 7 then
                            local num = tonumber((part:match("^%s*(.-)%s*$")))
                            if num then
                                State["jobs" .. i] = math.floor(num)
                                n = n + 1
                            end
                            i = i + 1
                        end
                    end
                elseif State[key] ~= nil then
                    if type(State[key]) == "boolean" then
                        State[key] = parse_bool(val, State[key])
                    elseif type(State[key]) == "number" then
                        State[key] = tonumber(val) or State[key]
                    else
                        State[key] = tostring(val):lower()
                    end
                    n = n + 1
                end
            end
        end
    end
    f:close()
    normalize_weights_to_100("rank", 8)
    normalize_weights_to_100("jobs", 7)
    StatusMsg = n > 0 and ("Loaded palomizer.ini (levels " .. weight_sum("rank", 8) ..
        " / jobs " .. weight_sum("jobs", 7) .. ")") or "Using defaults"
    return n > 0
end

local function save_to_disk()
    State.min_level = math.floor(clamp(State.min_level, 1, 80) + 0.5)
    State.max_level = math.floor(clamp(State.max_level, 1, 80) + 0.5)
    if State.min_level > State.max_level then
        State.min_level, State.max_level = State.max_level, State.min_level
    end
    State.seed = math.floor(clamp(State.seed, 0, 2147483647) + 0.5)
    State.apply_ready_sec = math.floor(clamp(State.apply_ready_sec, 0, 600) + 0.5)
    normalize_weights_to_100("rank", 8)
    normalize_weights_to_100("jobs", 7)
    if weight_sum("rank", 8) ~= 100 then
        StatusMsg = "SAVE BLOCKED - job levels must total 100"
        SaveBanner = StatusMsg
        return false
    end
    if weight_sum("jobs", 7) ~= 100 then
        StatusMsg = "SAVE BLOCKED - job counts must total 100"
        SaveBanner = StatusMsg
        return false
    end
    if State.role ~= "server" and State.role ~= "host" then
        State.role = "client"
    elseif State.role == "host" then
        State.role = "server"
    end
    if State.pool_mode ~= "list" then
        State.pool_mode = "all"
    end

    local text = string.format([[
role = %s
ranch_drops = %s
kit_sync = %s
seed = %d
pool_mode = %s
min_level = %d
max_level = %d
spawner_enabled = %s
work_roll = %s
exclude_boss = %s
exclude_tower_boss = %s
apply_ready_sec = %d
rank_weights = %d,%d,%d,%d,%d,%d,%d,%d
job_count_weights = %d,%d,%d,%d,%d,%d,%d
debug = %s
trace_log = %s
]],
        State.role,
        bool_str(State.ranch_drops),
        bool_str(State.kit_sync),
        State.seed,
        State.pool_mode,
        State.min_level,
        State.max_level,
        bool_str(State.spawner_enabled),
        bool_str(State.work_roll),
        bool_str(State.exclude_boss),
        bool_str(State.exclude_tower_boss),
        State.apply_ready_sec,
        State.rank1, State.rank2, State.rank3, State.rank4,
        State.rank5, State.rank6, State.rank7, State.rank8,
        State.jobs1, State.jobs2, State.jobs3, State.jobs4,
        State.jobs5, State.jobs6, State.jobs7,
        bool_str(State.debug),
        bool_str(State.trace_log)
    )

    local f = io.open(ini_path(), "w")
    if not f then
        StatusMsg = "SAVE FAILED"
        SaveBanner = StatusMsg
        return false
    end
    f:write(text)
    f:close()
    log("saved palomizer.ini")
    SaveBanner = "SAVED OK - new/reset world to apply"
    StatusMsg = SaveBanner
    ExecuteWithDelay(4500, function()
        if SaveBanner and SaveBanner:find("SAVED OK", 1, true) then
            SaveBanner = nil
            StatusMsg = "Settings on disk. New/reset world to apply."
        end
    end)
    return true
end

local function reset_defaults()
    State = copy_state(Defaults)
    local ok = save_to_disk()
    if ok then
        SaveBanner = "DEFAULTS SAVED - restart if already in a world"
        StatusMsg = SaveBanner
    end
end

local Rows = {
    { kind = "enum", key = "role", label = "Are you a",
      options = { "server", "client" },
      labels = { server = "Server", client = "Client" },
      tip = "Server: this PC hosts / rolls the world for everyone.\nClient: you join someone else and pull their kit." },
    { kind = "bool", key = "kit_sync", label = "Kit sync" },
    { kind = "bool", key = "ranch_drops", label = "Ranch drops" },

    { kind = "section", label = "Spawner" },
    { kind = "bool", key = "spawner_enabled", label = "Randomize Spawner?", yes_no = true },
    { kind = "int", key = "seed", label = "Seed (0=random)", min = 0, max = 2147483647, step = 1,
      tip = "Which roll to pull. 0 = new roll each world. Same seed + same dials below = same kit. Same seed + different dials = different kit. Type digits (E to edit). A/D will not crawl this." },
    { kind = "int", key = "min_level", label = "Min level", min = 1, max = 80, step = 1 },
    { kind = "int", key = "max_level", label = "Max level", min = 1, max = 80, step = 1 },
    { kind = "bool", key = "exclude_boss", label = "Exclude boss" },
    { kind = "bool", key = "exclude_tower_boss", label = "Exclude tower boss" },
    { kind = "int", key = "apply_ready_sec", label = "Apply ready sec", min = 0, max = 600, step = 5 },

    { kind = "section", label = "Jobs" },
    { kind = "bool", key = "work_roll", label = "Roll jobs" },
    { kind = "slider", key = "jobs1", label = "1 job", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "jobs2", label = "2 jobs", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "jobs3", label = "3 jobs", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "jobs4", label = "4 jobs", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "jobs5", label = "5 jobs", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "jobs6", label = "6 jobs", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "jobs7", label = "7 jobs", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "rank1", label = "Job level 1", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "rank2", label = "Job level 2", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "rank3", label = "Job level 3", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "rank4", label = "Job level 4", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "rank5", label = "Job level 5", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "rank6", label = "Job level 6", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "rank7", label = "Job level 7", min = 0, max = 100, step = 1, when = "work_roll" },
    { kind = "slider", key = "rank8", label = "Job level 8", min = 0, max = 100, step = 1, when = "work_roll" },

    { kind = "section", label = "Debug" },
    { kind = "bool", key = "debug", label = "Debug" },
    { kind = "bool", key = "trace_log", label = "Trace log" },

    { kind = "section", label = "Save" },
    { kind = "action", id = "open_ini", label = "Open ini folder",
      tip = "Copy palomizer.ini from here. For dedicated: set Are you a to Server, SAVE, then copy that file to the server." },
    { kind = "action", id = "save", label = "SAVE" },
    { kind = "action", id = "reload", label = "RELOAD from disk" },
    { kind = "action", id = "defaults", label = "Reset defaults + Save" },
    { kind = "action", id = "close", label = "CLOSE" },
}

local function row_visible(row)
    if not row then return false end
    if row.kind == "section" then return true end
    if row.when == "work_roll" then return State.work_roll == true end
    return true
end

local function row_height(row)
    if row.kind == "section" then return SECTION_H end
    if row.kind == "bool" then return BOOL_H end
    if row.kind == "slider" then return SLIDER_H end
    if row.kind == "action" then
        if row.tip and row.tip ~= "" then return ACTION_H + 36 end
        return ACTION_H
    end
    if row.tip and row.tip ~= "" then return VALUE_H + 28 end
    return VALUE_H
end

local function enum_index(row)
    local cur = tostring(State[row.key] or "")
    for i, opt in ipairs(row.options) do
        if opt == cur then return i end
    end
    return 1
end

local function fmt_value(row)
    if row.kind == "bool" then
        if row.yes_no then
            return State[row.key] and "Yes" or "No"
        end
        return State[row.key] and "ON" or "OFF"
    elseif row.kind == "int" or row.kind == "slider" then
        if row.key == "seed" and SeedTyping then
            return SeedTypingBuffer .. "_"
        end
        return tostring(math.floor(State[row.key] or 0))
    elseif row.kind == "enum" then
        local v = tostring(State[row.key] or "")
        if row.labels and row.labels[v] then return row.labels[v] end
        return v
    end
    return ""
end

local function safe_set_text(block, str)
    if not block or not block:IsValid() then return end
    pcall(function()
        block:SetText(FText(tostring(str)))
    end)
end

local function style_text(block, size, color)
    if not block or not block:IsValid() then return end
    pcall(function() block.Font.Size = size end)
    pcall(function() block:SetColorAndOpacity(color) end)
end

local function ensure_cursor_visible()
    if row_visible(Rows[Cursor]) and Rows[Cursor].kind ~= "section" then return end
    for i = Cursor, #Rows do
        if row_visible(Rows[i]) and Rows[i].kind ~= "section" then
            Cursor = i
            return
        end
    end
    for i = 1, #Rows do
        if row_visible(Rows[i]) and Rows[i].kind ~= "section" then
            Cursor = i
            return
        end
    end
    Cursor = 1
end

local refresh_panel

local function sync_slider_widgets(skip_key)
    for i, rw in ipairs(Panel.row_widgets) do
        local row = Rows[i]
        if row and row.kind == "slider" and rw.slider and rw.slider:IsValid() then
            if not skip_key or row.key ~= skip_key then
                pcall(function() rw.slider:SetValue(State[row.key] or 0) end)
            end
            if rw.value and rw.value:IsValid() then
                safe_set_text(rw.value, tostring(math.floor(State[row.key] or 0)))
            end
        end
    end
end

local function apply_row_visibility()
    for i, rw in ipairs(Panel.row_widgets) do
        local row = Rows[i]
        if row and rw.row_block and rw.row_block:IsValid() then
            local vis = row_visible(row) and VIS_SELFHIT or VIS_HIDDEN
            pcall(function() rw.row_block:SetVisibility(vis) end)
        elseif row and row.kind == "section" and rw.section and rw.section:IsValid() then
            pcall(function() rw.section:SetVisibility(VIS_SELFHIT) end)
        elseif row and row.kind == "action" and rw.action_bg and rw.action_bg:IsValid() then
            pcall(function() rw.action_bg:SetVisibility(VIS_SELFHIT) end)
        end
    end
end

local function refresh_bool_row(rw, row)
    local on = State[row.key] == true
    if rw.on_bg and rw.on_bg:IsValid() then
        pcall(function() rw.on_bg:SetBrushColor(on and PAL.ON_BG or PAL.BTN_DIM) end)
    end
    if rw.off_bg and rw.off_bg:IsValid() then
        pcall(function() rw.off_bg:SetBrushColor((not on) and PAL.OFF_BG or PAL.BTN_DIM) end)
    end
    if rw.on_txt and rw.on_txt:IsValid() then
        style_text(rw.on_txt, FONT_LABEL, on and PAL.ON_TEXT or PAL.MUTED)
    end
    if rw.off_txt and rw.off_txt:IsValid() then
        style_text(rw.off_txt, FONT_LABEL, (not on) and PAL.OFF_TEXT or PAL.MUTED)
    end
end

local function refresh_row_highlight(i)
    local row = Rows[i]
    local rw = Panel.row_widgets[i]
    if not row or not rw then return end
    local active = (i == Cursor)
    pcall(function()
        if row.kind == "bool" then
            if rw.label and rw.label:IsValid() then
                style_text(rw.label, FONT_LABEL, active and PAL.ACCENT or PAL.LABEL)
            end
        elseif row.kind == "action" then
            if rw.action_bg and rw.action_bg:IsValid() then
                rw.action_bg:SetBrushColor(active and PAL.BTN_ACTIVE or (row.id == "save" and PAL.BTN_SAVE or PAL.BTN))
            end
            if rw.action_txt and rw.action_txt:IsValid() then
                style_text(rw.action_txt, FONT_LABEL, active and PAL.ACCENT or PAL.LABEL)
            end
        elseif rw.label and rw.label:IsValid() then
            style_text(rw.label, FONT_LABEL, active and PAL.ACCENT or PAL.LABEL)
            if rw.value and rw.value:IsValid() then
                style_text(rw.value, FONT_VALUE, active and PAL.ACCENT or PAL.MUTED)
            end
        end
    end)
end

local function rebuild_row_layout()
    Panel.row_layout = {}
    local y = 0
    for i, row in ipairs(Rows) do
        local h = row_visible(row) and row_height(row) or 0
        Panel.row_layout[#Panel.row_layout + 1] = { row_index = i, top = y, height = h, kind = row.kind }
        y = y + h
    end
    Panel.content_h = y
end

local function scroll_row_into_view(idx)
    if not Panel.scroll or not Panel.scroll:IsValid() then return end
    local layout = Panel.row_layout[idx]
    if not layout or layout.height <= 0 then return end
    local top = layout.top
    local bottom = top + layout.height
    local off = 0
    pcall(function() off = Panel.scroll:GetScrollOffset() or 0 end)
    if top < off then
        pcall(function() Panel.scroll:SetScrollOffset(top) end)
    elseif bottom > off + SCROLL_H then
        pcall(function() Panel.scroll:SetScrollOffset(bottom - SCROLL_H) end)
    end
end

local function make_toggle(parent, HBoxCls, TextCls, BorderCls, name, label)
    local bg = StaticConstructObject(BorderCls, parent, FName(name .. "Bg"))
    bg:SetPadding({ Left = 12, Top = 5, Right = 12, Bottom = 5 })
    pcall(function() bg:SetMinDesiredWidth(44) end)
    bg:SetBrushColor(PAL.BTN_DIM)
    local txt = StaticConstructObject(TextCls, bg, FName(name .. "Txt"))
    safe_set_text(txt, label)
    style_text(txt, FONT_LABEL, PAL.MUTED)
    bg:SetContent(txt)
    bg.Visibility = VIS_SELFHIT
    parent:AddChildToHorizontalBox(bg)
    return bg, txt
end

local function destroy_panel()
    if Panel.widget and Panel.widget:IsValid() then
        pcall(function() Panel.widget:RemoveFromViewport() end)
    end
    Panel.widget = nil
    Panel.border = nil
    Panel.title = nil
    Panel.tip = nil
    Panel.scroll = nil
    Panel.row_widgets = {}
    Panel.row_layout = {}
    Panel.content_h = 0
end

local function set_panel_visible(vis)
    if not Panel.widget or not Panel.widget:IsValid() then return end
    if vis then
        pcall(function()
            Panel.widget:AddToViewport(120)
            Panel.widget:SetVisibility(VIS_SELFHIT)
        end)
        if Panel.hint and Panel.hint:IsValid() then
            pcall(function() Panel.hint:SetVisibility(VIS_HIDDEN) end)
        end
    else
        pcall(function()
            Panel.widget:SetVisibility(VIS_HIDDEN)
            Panel.widget:RemoveFromViewport()
        end)
        if Panel.hint and Panel.hint:IsValid() then
            pcall(function() Panel.hint:SetVisibility(VIS_SELFHIT) end)
        end
    end
end

local function hide_tip()
    if Panel.hint and Panel.hint:IsValid() then
        pcall(function()
            Panel.hint:SetVisibility(VIS_HIDDEN)
            Panel.hint:RemoveFromParent()
            Panel.hint:RemoveFromViewport()
        end)
    end
    Panel.hint = nil
    Panel.hint_text = nil
end

local function close_panel()
    if SeedTyping then
        SeedTyping = false
        SeedTypingBuffer = ""
    end
    Open = false
    set_panel_visible(false)
    log("closed")
end

local function get_viewport_size()
    local w, h = 1920, 1080
    pcall(function()
        local pc = UEHelpers.GetPlayerController()
        if pc and pc:IsValid() and pc.GetViewportSize then
            local size = { X = w, Y = h }
            pc:GetViewportSize(size)
            w = size.X or w
            h = size.Y or h
        end
    end)
    return w, h
end

local function fit_panel_to_screen()
    local _, vp_h = get_viewport_size()
    PANEL_H = math.min(700, math.max(380, vp_h - 24))
    SCROLL_H = math.max(160, PANEL_H - 200)
end

local function cursor_on_seed_row()
    local row = Rows[Cursor]
    return row and row.key == "seed"
end

local function begin_seed_typing(initial_digit)
    SeedTyping = true
    if initial_digit then
        SeedTypingBuffer = initial_digit
    else
        SeedTypingBuffer = tostring(math.floor(State.seed or 0))
    end
    StatusMsg = "Typing seed: " .. SeedTypingBuffer .. " (Enter ok, Esc cancel)"
    if refresh_panel then pcall(refresh_panel) end
end

local function cancel_seed_typing()
    if not SeedTyping then return end
    SeedTyping = false
    SeedTypingBuffer = ""
    StatusMsg = "Seed edit cancelled"
    if refresh_panel then pcall(refresh_panel) end
end

local function commit_seed_typing()
    if not SeedTyping then return end
    local text = SeedTypingBuffer
    SeedTyping = false
    SeedTypingBuffer = ""
    if text == nil or text == "" then
        StatusMsg = "Seed edit cancelled"
        if refresh_panel then pcall(refresh_panel) end
        return
    end
    local n = tonumber(text)
    if n == nil then
        StatusMsg = "Invalid seed (digits only)"
        if refresh_panel then pcall(refresh_panel) end
        return
    end
    State.seed = math.floor(clamp(n, 0, 2147483647) + 0.5)
    StatusMsg = "Seed = " .. tostring(State.seed) .. " (SAVE to write)"
    if refresh_panel then pcall(refresh_panel) end
end

local function seed_type_digit(d)
    if not SeedTyping then return end
    if #SeedTypingBuffer >= 10 then return end
    if SeedTypingBuffer == "0" then
        SeedTypingBuffer = d
    else
        SeedTypingBuffer = SeedTypingBuffer .. d
    end
    local preview = tonumber(SeedTypingBuffer) or 0
    if preview > 2147483647 then
        SeedTypingBuffer = "2147483647"
    end
    StatusMsg = "Typing seed: " .. SeedTypingBuffer .. " (Enter ok, Esc cancel)"
    if refresh_panel then pcall(refresh_panel) end
end

local function seed_type_backspace()
    if not SeedTyping then return end
    if #SeedTypingBuffer <= 1 then
        SeedTypingBuffer = "0"
    else
        SeedTypingBuffer = SeedTypingBuffer:sub(1, -2)
    end
    StatusMsg = "Typing seed: " .. SeedTypingBuffer .. " (Enter ok, Esc cancel)"
    if refresh_panel then pcall(refresh_panel) end
end

local function build_tip_text()
    if SaveBanner and SaveBanner ~= "" then return SaveBanner end
    local row = Rows[Cursor]
    if SeedTyping then
        return "Typing seed: " .. SeedTypingBuffer .. " (Enter ok, Esc cancel)"
    end
    if row and row.key == "seed" then
        return row.tip or "Seed picks which roll. Dials below set the odds. Type digits to enter."
    end
    if row and row.kind == "slider" then
        return "Drag the slider or A/D. Job levels / job counts always total 100."
    end
    if row and row.key == "work_roll" then
        return "Enable to show job count and job level sliders below."
    end
    if row and row.tip and row.tip ~= "" then
        return row.tip
    end
    return StatusMsg or "W/S move | A/D change | E/Space/Enter | U save | F7/Esc close"
end

refresh_panel = function()
    init_palette()
    if not Panel.widget or not Panel.widget:IsValid() then return end
    if Panel.title and Panel.title:IsValid() then
        if SaveBanner and SaveBanner:find("SAVED OK", 1, true) then
            safe_set_text(Panel.title, "SAVED OK")
            style_text(Panel.title, FONT_TITLE, PAL.SAVED)
        else
            safe_set_text(Panel.title, "Pal-O-Mizer Settings")
            style_text(Panel.title, FONT_TITLE, PAL.TITLE)
        end
    end
    if Panel.tip and Panel.tip:IsValid() then
        safe_set_text(Panel.tip, build_tip_text())
        style_text(Panel.tip, FONT_DESC, PAL.DESC)
    end
    apply_row_visibility()
    rebuild_row_layout()
    sync_slider_widgets(nil)
    for i, rw in ipairs(Panel.row_widgets) do
        local row = Rows[i]
        if row and rw then
            if row.kind == "bool" then
                refresh_bool_row(rw, row)
            elseif (row.kind == "int" or row.kind == "enum") and rw.value and rw.value:IsValid() then
                safe_set_text(rw.value, fmt_value(row))
            elseif row.kind == "slider" and rw.value and rw.value:IsValid() then
                safe_set_text(rw.value, tostring(math.floor(State[row.key] or 0)))
            end
            refresh_row_highlight(i)
        end
    end
end

local function create_panel()
    destroy_panel()
    init_palette()
    fit_panel_to_screen()

    local gi = UEHelpers.GetGameInstance()
    if not gi or not gi:IsValid() then return false end

    local hud
    local ok, err = pcall(function()
        local UserWidgetCls = StaticFindObject("/Script/UMG.UserWidget")
        local WidgetTreeCls = StaticFindObject("/Script/UMG.WidgetTree")
        local CanvasCls = StaticFindObject("/Script/UMG.CanvasPanel")
        local TextCls = StaticFindObject("/Script/UMG.TextBlock")
        local BorderCls = StaticFindObject("/Script/UMG.Border")
        local VBoxCls = StaticFindObject("/Script/UMG.VerticalBox")
        local HBoxCls = StaticFindObject("/Script/UMG.HorizontalBox")
        local ScrollCls = StaticFindObject("/Script/UMG.ScrollBox")
        local SizeBoxCls = StaticFindObject("/Script/UMG.SizeBox")
        local SpacerCls = StaticFindObject("/Script/UMG.Spacer")
        local SliderCls = StaticFindObject("/Script/UMG.Slider")

        hud = StaticConstructObject(UserWidgetCls, gi, FName("PalOMizerHUD"))
        hud.WidgetTree = StaticConstructObject(WidgetTreeCls, hud, FName("PalOMizerTree"))
        local canvas = StaticConstructObject(CanvasCls, hud.WidgetTree, FName("PalOMizerCanvas"))
        hud.WidgetTree.RootWidget = canvas

        local blocker = StaticConstructObject(BorderCls, canvas, FName("PalOMizerBlocker"))
        blocker:SetBrushColor(FLinearColor(0.0, 0.0, 0.0, 0.72))
        blocker.Visibility = 3
        local blocker_slot = canvas:AddChildToCanvas(blocker)
        blocker_slot:SetAnchors({ Minimum = { X = 0.0, Y = 0.0 }, Maximum = { X = 1.0, Y = 1.0 } })
        blocker_slot:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })

        local border = StaticConstructObject(BorderCls, canvas, FName("PalOMizerBorder"))
        border:SetBrushColor(PAL.BG)
        border:SetPadding({ Left = 16, Top = 14, Right = 16, Bottom = 14 })
        local border_slot = canvas:AddChildToCanvas(border)
        border_slot:SetAutoSize(false)
        border_slot:SetSize({ X = PANEL_W, Y = PANEL_H })
        border_slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
        border_slot:SetAlignment({ X = 0.5, Y = 0.5 })
        border_slot:SetPosition({ X = 0, Y = 0 })

        local main_vbox = StaticConstructObject(VBoxCls, border, FName("PalOMizerMainVBox"))
        border:SetContent(main_vbox)

        local title = StaticConstructObject(TextCls, main_vbox, FName("PalOMizerTitle"))
        safe_set_text(title, "Pal-O-Mizer Settings")
        style_text(title, FONT_TITLE, PAL.TITLE)
        main_vbox:AddChildToVerticalBox(title)

        local scroll = StaticConstructObject(ScrollCls, main_vbox, FName("PalOMizerScroll"))
        pcall(function() scroll:SetScrollBarVisibility(2) end)
        pcall(function() scroll:SetConsumeMouseWheel(1) end)

        local scroll_wrap = StaticConstructObject(SizeBoxCls, main_vbox, FName("PalOMizerScrollWrap"))
        pcall(function() scroll_wrap:SetWidthOverride(PANEL_W - 32) end)
        pcall(function() scroll_wrap:SetHeightOverride(SCROLL_H) end)
        scroll_wrap:SetContent(scroll)
        main_vbox:AddChildToVerticalBox(scroll_wrap)

        local row_vbox = StaticConstructObject(VBoxCls, scroll, FName("PalOMizerRowVBox"))
        scroll:AddChild(row_vbox)

        Panel.row_widgets = {}
        for i, row in ipairs(Rows) do
            local rw = { row_index = i }
            if row.kind == "section" then
                local sec_box = StaticConstructObject(VBoxCls, row_vbox, FName("Sec" .. i))
                local sec_text = StaticConstructObject(TextCls, sec_box, FName("SecText" .. i))
                safe_set_text(sec_text, row.label)
                style_text(sec_text, FONT_LABEL, PAL.ACCENT)
                sec_box:AddChildToVerticalBox(sec_text)
                local line = StaticConstructObject(BorderCls, sec_box, FName("SecLine" .. i))
                pcall(function() line:SetMinDesiredHeight(2) end)
                line:SetBrushColor(PAL.LINE)
                sec_box:AddChildToVerticalBox(line)
                row_vbox:AddChildToVerticalBox(sec_box)
                rw.section = sec_box
                rw.row_block = sec_box
            elseif row.kind == "bool" then
                local block = StaticConstructObject(VBoxCls, row_vbox, FName("Bool" .. i))
                local top = StaticConstructObject(HBoxCls, block, FName("BoolTop" .. i))
                local label = StaticConstructObject(TextCls, top, FName("BoolLabel" .. i))
                safe_set_text(label, row.label)
                style_text(label, FONT_LABEL, PAL.LABEL)
                top:AddChildToHorizontalBox(label)
                if SpacerCls then
                    local spacer = StaticConstructObject(SpacerCls, top, FName("BoolSp" .. i))
                    pcall(function()
                        local slot = top:AddChildToHorizontalBox(spacer)
                        slot:SetSize({ SizeRule = 1, Value = 1.0 })
                    end)
                end
                local on_lbl = row.yes_no and "Yes" or "ON"
                local off_lbl = row.yes_no and "No" or "OFF"
                rw.on_bg, rw.on_txt = make_toggle(top, HBoxCls, TextCls, BorderCls, "On" .. i, on_lbl)
                rw.off_bg, rw.off_txt = make_toggle(top, HBoxCls, TextCls, BorderCls, "Off" .. i, off_lbl)
                block:AddChildToVerticalBox(top)
                row_vbox:AddChildToVerticalBox(block)
                rw.label = label
                rw.row_block = block
            elseif row.kind == "action" then
                local block = StaticConstructObject(VBoxCls, row_vbox, FName("ActBlock" .. i))
                local btn_bg = StaticConstructObject(BorderCls, block, FName("Act" .. i))
                btn_bg:SetPadding({ Left = 10, Top = 6, Right = 10, Bottom = 6 })
                btn_bg:SetBrushColor(row.id == "save" and PAL.BTN_SAVE or PAL.BTN)
                local btn_txt = StaticConstructObject(TextCls, btn_bg, FName("ActTxt" .. i))
                safe_set_text(btn_txt, row.label)
                style_text(btn_txt, FONT_LABEL, PAL.LABEL)
                btn_bg:SetContent(btn_txt)
                btn_bg.Visibility = VIS_SELFHIT
                block:AddChildToVerticalBox(btn_bg)
                if row.tip and row.tip ~= "" then
                    local desc = StaticConstructObject(TextCls, block, FName("ActDesc" .. i))
                    safe_set_text(desc, row.tip)
                    style_text(desc, FONT_DESC, PAL.DESC)
                    pcall(function() desc:SetAutoWrapText(true) end)
                    block:AddChildToVerticalBox(desc)
                    rw.desc = desc
                end
                row_vbox:AddChildToVerticalBox(block)
                rw.action_bg = btn_bg
                rw.action_txt = btn_txt
                rw.row_block = block
            elseif row.kind == "slider" then
                local block = StaticConstructObject(VBoxCls, row_vbox, FName("Slider" .. i))
                local top = StaticConstructObject(HBoxCls, block, FName("SliderTop" .. i))
                local label = StaticConstructObject(TextCls, top, FName("SliderLabel" .. i))
                safe_set_text(label, row.label)
                style_text(label, FONT_LABEL, PAL.LABEL)
                top:AddChildToHorizontalBox(label)
                if SpacerCls then
                    local spacer = StaticConstructObject(SpacerCls, top, FName("SliderSp" .. i))
                    pcall(function()
                        local slot = top:AddChildToHorizontalBox(spacer)
                        slot:SetSize({ SizeRule = 1, Value = 1.0 })
                    end)
                end
                local value = StaticConstructObject(TextCls, top, FName("SliderVal" .. i))
                safe_set_text(value, tostring(math.floor(State[row.key] or 0)))
                style_text(value, FONT_VALUE, PAL.ACCENT)
                top:AddChildToHorizontalBox(value)
                block:AddChildToVerticalBox(top)

                if SliderCls and SliderCls:IsValid() then
                    local slider = StaticConstructObject(SliderCls, block, FName("SliderWidget" .. i))
                    pcall(function()
                        if slider.SetMinValue then slider:SetMinValue(0.0) end
                        if slider.SetMaxValue then slider:SetMaxValue(100.0) end
                        if slider.SetStepSize then slider:SetStepSize(1.0) end
                        if slider.SetValue then slider:SetValue(State[row.key] or 0) end
                        slider.Visibility = VIS_SELFHIT
                    end)
                    local wrap = StaticConstructObject(SizeBoxCls, block, FName("SliderWrap" .. i))
                    pcall(function()
                        wrap:SetWidthOverride(PANEL_W - 48)
                        wrap:SetHeightOverride(22)
                    end)
                    wrap:SetContent(slider)
                    block:AddChildToVerticalBox(wrap)
                    rw.slider = slider
                end

                row_vbox:AddChildToVerticalBox(block)
                rw.label = label
                rw.value = value
                rw.row_block = block
            else
                local block = StaticConstructObject(VBoxCls, row_vbox, FName("Val" .. i))
                local top = StaticConstructObject(HBoxCls, block, FName("ValTop" .. i))
                local label = StaticConstructObject(TextCls, top, FName("ValLabel" .. i))
                safe_set_text(label, row.label)
                style_text(label, FONT_LABEL, PAL.LABEL)
                top:AddChildToHorizontalBox(label)
                if SpacerCls then
                    local spacer = StaticConstructObject(SpacerCls, top, FName("ValSp" .. i))
                    pcall(function()
                        local slot = top:AddChildToHorizontalBox(spacer)
                        slot:SetSize({ SizeRule = 1, Value = 1.0 })
                    end)
                end
                local value = StaticConstructObject(TextCls, top, FName("ValValue" .. i))
                safe_set_text(value, fmt_value(row))
                style_text(value, FONT_VALUE, PAL.ACCENT)
                top:AddChildToHorizontalBox(value)
                block:AddChildToVerticalBox(top)
                if row.tip and row.tip ~= "" then
                    local desc = StaticConstructObject(TextCls, block, FName("ValDesc" .. i))
                    safe_set_text(desc, row.tip)
                    style_text(desc, FONT_DESC, PAL.DESC)
                    pcall(function() desc:SetAutoWrapText(true) end)
                    block:AddChildToVerticalBox(desc)
                    rw.desc = desc
                end
                row_vbox:AddChildToVerticalBox(block)
                rw.label = label
                rw.value = value
                rw.row_block = block
            end
            Panel.row_widgets[i] = rw
        end

        local tip = StaticConstructObject(TextCls, main_vbox, FName("PalOMizerTip"))
        style_text(tip, FONT_DESC, PAL.DESC)
        tip:SetAutoWrapText(true)
        safe_set_text(tip, build_tip_text())
        main_vbox:AddChildToVerticalBox(tip)

        canvas.Visibility = VIS_SELFHIT
        border.Visibility = VIS_SELFHIT
        hud:SetVisibility(VIS_HIDDEN)
        -- built the panel and it poped on boot. title tip only until F7, learned that live

        Panel.border = border
        Panel.title = title
        Panel.tip = tip
        Panel.scroll = scroll
    end)

    if not ok then
        log("create_panel failed: " .. tostring(err))
        destroy_panel()
        return false
    end
    Panel.widget = hud
    rebuild_row_layout()
    refresh_panel()
    log("UMG panel created (with job level sliders)")
    return true
end

local function create_hint()
    if Panel.hint and Panel.hint:IsValid() then return true end
    local gi = UEHelpers.GetGameInstance()
    if not gi or not gi:IsValid() then return false end
    local ok, err = pcall(function()
        local UserWidgetCls = StaticFindObject("/Script/UMG.UserWidget")
        local WidgetTreeCls = StaticFindObject("/Script/UMG.WidgetTree")
        local CanvasCls = StaticFindObject("/Script/UMG.CanvasPanel")
        local TextCls = StaticFindObject("/Script/UMG.TextBlock")

        local hud = StaticConstructObject(UserWidgetCls, gi, FName("PalOMizerHint"))
        hud.WidgetTree = StaticConstructObject(WidgetTreeCls, hud, FName("PalOMizerHintTree"))
        local canvas = StaticConstructObject(CanvasCls, hud.WidgetTree, FName("PalOMizerHintCanvas"))
        hud.WidgetTree.RootWidget = canvas
        local textBlock = StaticConstructObject(TextCls, canvas, FName("PalOMizerHintText"))
        textBlock.Font.Size = 15
        textBlock:SetColorAndOpacity(FSlateColor(0.95, 0.88, 0.55, 1.0))
        safe_set_text(textBlock, "Pal-O-Mizer - Hit F7")
        local slot = canvas:AddChildToCanvas(textBlock)
        slot:SetAutoSize(true)
        slot:SetAnchors({ Minimum = { X = 1, Y = 0 }, Maximum = { X = 1, Y = 0 } })
        slot:SetAlignment({ X = 1, Y = 0 })
        slot:SetPosition({ X = -24, Y = 24 })
        hud:AddToViewport(110)
        Panel.hint = hud
        Panel.hint_text = textBlock
    end)
    if not ok then
        log("hint failed: " .. tostring(err))
        return false
    end
    return true
end

local function get_world_name_lower()
    local ok, name = pcall(function()
        local w = UEHelpers.GetWorld()
        if not w or not w:IsValid() then return "" end
        local full = ""
        pcall(function()
            if w.GetFullName then full = w:GetFullName() or "" end
        end)
        return string.lower(tostring(full or ""))
    end)
    if ok and type(name) == "string" then return name end
    return ""
end

local function is_on_title_map()
    if get_world_name_lower():find("pl_title", 1, true) then
        SeenTitle = true
        return true
    end
    return false
end

local function has_player_character()
    local ok, list = pcall(function() return FindAllOf("PalPlayerCharacter") end)
    if not ok or type(list) ~= "table" then return false end
    for _, obj in pairs(list) do
        if obj and obj:IsValid() then return true end
    end
    return false
end

local function should_lock_settings()
    if is_on_title_map() then return nil end
    local n = get_world_name_lower()
    if n:find("mainworld", 1, true) then return "main world" end
    if has_player_character() then return "player character" end
    if SeenTitle and n ~= "" then
        if not n:find("pl_title", 1, true)
            and not n:find("pl_login", 1, true)
            and not n:find("pl_splash", 1, true) then
            return "left title"
        end
    end
    return nil
end

local function unlock_settings(reason)
    if not SettingsLocked then return end
    SettingsLocked = false
    log("settings unlocked (" .. tostring(reason) .. ")")
end

local function lock_settings(reason)
    if is_on_title_map() then
        unlock_settings("still on title")
        return
    end
    if SettingsLocked then
        hide_tip()
        if Open then close_panel() end
        return
    end
    SettingsLocked = true
    if Open then close_panel() end
    hide_tip()
    log("settings locked (" .. tostring(reason) .. ")")
end

local function open_ini_folder()
    local dir = tostring(MOD_DIR or ""):gsub("[/\\]+$", "")
    if dir == "" or (not dir:match("^%a:[/\\]") and not dir:match("^[/\\]")) then
        local src = debug.getinfo(1, "S").source
        if type(src) == "string" and src:sub(1, 1) == "@" then src = src:sub(2) end
        local scripts = tostring(src or ""):match("^(.*[/\\])") or ""
        local mod = scripts:gsub("[/\\]Scripts[/\\]?$", ""):gsub("[/\\]$", "")
        if mod ~= "" then dir = mod end
    end
    if not dir or dir == "" then
        StatusMsg = "Ini folder unknown"
        return false
    end

    local win = dir:gsub("/", "\\")
    if win:sub(1, 1) == "\\" and not win:match("^\\\\") and not win:match("^%a:\\") then
        win = "Z:" .. win
    end

    pcall(function() os.execute('explorer /select,"' .. win .. '\\palomizer.ini"') end)
    pcall(function() os.execute('explorer "' .. win .. '"') end)

    if State.role ~= "server" then
        StatusMsg = "Opened folder. Dedicated: set Are you a = Server, SAVE, then copy palomizer.ini"
    else
        StatusMsg = "Opened folder. Copy palomizer.ini to the dedicated server"
    end
    return true
end

local function nudge(row, dir)
    if SeedTyping then return end
    if not row or not row_visible(row) then return end
    if row.kind == "section" then return end
    if row.key == "seed" then
        StatusMsg = "Press E or type digits to edit seed (too large for A/D)"
        refresh_panel()
        return
    end
    if row.kind == "bool" then
        State[row.key] = not State[row.key]
        if row.yes_no then
            StatusMsg = row.label .. " " .. (State[row.key] and "Yes" or "No")
        else
            StatusMsg = row.label .. (State[row.key] and " = ON" or " = OFF")
        end
        if row.key == "work_roll" then
            ensure_cursor_visible()
        end
    elseif row.kind == "slider" then
        nudge_slider_key(row.key, dir * (row.step or 1))
    elseif row.kind == "int" then
        local v = math.floor(State[row.key] or 0) + dir * (row.step or 1)
        State[row.key] = math.floor(clamp(v, row.min, row.max))
        StatusMsg = row.label .. " = " .. tostring(State[row.key])
    elseif row.kind == "enum" then
        local idx = enum_index(row) + dir
        if idx < 1 then idx = #row.options end
        if idx > #row.options then idx = 1 end
        State[row.key] = row.options[idx]
        local shown = (row.labels and row.labels[State[row.key]]) or State[row.key]
        StatusMsg = row.label .. " " .. tostring(shown)
    elseif row.kind == "action" then
        if row.id == "open_ini" then
            open_ini_folder()
        elseif row.id == "save" then
            save_to_disk()
        elseif row.id == "reload" then
            load_from_disk()
            ensure_cursor_visible()
            StatusMsg = "Reloaded from palomizer.ini"
        elseif row.id == "defaults" then
            reset_defaults()
            ensure_cursor_visible()
        elseif row.id == "close" then
            close_panel()
            return
        end
    end
    refresh_panel()
end

local function move_cursor(delta)
    if SeedTyping then
        cancel_seed_typing()
    end
    local n = #Rows
    if n < 1 then return end
    local steps = 0
    repeat
        Cursor = Cursor + delta
        if Cursor < 1 then Cursor = n end
        if Cursor > n then Cursor = 1 end
        steps = steps + 1
    until (row_visible(Rows[Cursor]) and Rows[Cursor].kind ~= "section") or steps > n
    refresh_panel()
    scroll_row_into_view(Cursor)
end

local function activate_row()
    local row = Rows[Cursor]
    if not row then return end
    if SeedTyping then
        commit_seed_typing()
        return
    end
    if row.key == "seed" then
        begin_seed_typing()
        return
    end
    if row.kind == "bool" then
        nudge(row, 1)
        return
    end
    nudge(row, 1)
end

local function poll_sliders()
    if not Open or SliderBusy or SettingsLocked then return end
    for i, rw in ipairs(Panel.row_widgets) do
        local row = Rows[i]
        if row and row.kind == "slider" and row_visible(row) and rw.slider and rw.slider:IsValid() then
            local v = State[row.key] or 0
            pcall(function() v = rw.slider:GetValue() end)
            v = math.floor((tonumber(v) or 0) + 0.5)
            if v < 0 then v = 0 end
            if v > 100 then v = 100 end
            local cur = math.floor(State[row.key] or 0)
            if v ~= cur then
                SliderBusy = true
                nudge_slider_key(row.key, v - cur)
                sync_slider_widgets(nil)
                if rw.value and rw.value:IsValid() then
                    safe_set_text(rw.value, tostring(math.floor(State[row.key] or 0)))
                end
                if Panel.tip and Panel.tip:IsValid() then
                    safe_set_text(Panel.tip, build_tip_text())
                end
                SliderBusy = false
                return
            end
        end
    end
end

local function ensure_preworld_ui()
    if Panel.widget and not Panel.widget:IsValid() then
        Panel.widget = nil
        Open = false
    end
    if Open then return end

    if SettingsLocked then
        if is_on_title_map() then
            unlock_settings("back on title")
            create_hint()
        end
        return
    end

    if is_on_title_map() then
        if Panel.hint and Panel.hint:IsValid() then return end
        create_hint()
        return
    end

    local lock_reason = should_lock_settings()
    if lock_reason then
        lock_settings(lock_reason)
        return
    end

    hide_tip()
end

local function toggle_open()
    if is_on_title_map() then
        SettingsLocked = false
    elseif SettingsLocked or should_lock_settings() or not is_on_title_map() then
        lock_settings("open blocked")
        return
    end
    if Open then
        close_panel()
        return
    end
    load_from_disk()
    if not create_panel() then
        StatusMsg = "UI not ready yet - wait on title"
        log(StatusMsg)
        return
    end
    Open = true
    Cursor = 1
    ensure_cursor_visible()
    refresh_panel()
    set_panel_visible(true)
    scroll_row_into_view(Cursor)
    log("opened")
end

local function safe_bind(key, mods, fn)
    if key == nil then return false end
    local ok, err = pcall(function()
        if mods then
            RegisterKeyBind(key, mods, fn)
        else
            RegisterKeyBind(key, fn)
        end
    end)
    if not ok then
        log("bind failed: " .. tostring(err))
    end
    return ok
end

local function when_open(fn)
    return function()
        if not Open or SettingsLocked then return end
        ExecuteInGameThread(function()
            local ok, err = pcall(fn)
            if not ok then log("input error: " .. tostring(err)) end
        end)
    end
end

local function bind_keys()
    safe_bind(Key.F7, {}, function()
        ExecuteInGameThread(function()
            local ok, err = pcall(toggle_open)
            if not ok then log("F7 error: " .. tostring(err)) end
        end)
    end)

    safe_bind(Key.ESCAPE, {}, when_open(function()
        if SeedTyping then
            cancel_seed_typing()
        else
            close_panel()
        end
    end))

    safe_bind(Key.W, {}, when_open(function() move_cursor(-1) end))
    safe_bind(Key.S, {}, when_open(function() move_cursor(1) end))
    safe_bind(Key.A, {}, when_open(function() nudge(Rows[Cursor], -1) end))
    safe_bind(Key.D, {}, when_open(function() nudge(Rows[Cursor], 1) end))
    safe_bind(Key.SPACE, {}, when_open(function() activate_row() end))
    safe_bind(Key.ENTER, {}, when_open(function()
        if SeedTyping then
            commit_seed_typing()
        else
            activate_row()
        end
    end))
    safe_bind(Key.E, {}, when_open(function()
        if SeedTyping then
            commit_seed_typing()
        else
            activate_row()
        end
    end))
    safe_bind(Key.U, {}, when_open(function()
        if SeedTyping then
            commit_seed_typing()
        end
        save_to_disk()
        refresh_panel()
    end))

    pcall(function()
        safe_bind(Key.BACK_SPACE, {}, when_open(function()
            if SeedTyping then seed_type_backspace() end
        end))
    end)
    pcall(function()
        safe_bind(Key.BACKSPACE, {}, when_open(function()
            if SeedTyping then seed_type_backspace() end
        end))
    end)

    local digit_binds = {
        { Key.ZERO, "0" }, { Key.ONE, "1" }, { Key.TWO, "2" }, { Key.THREE, "3" },
        { Key.FOUR, "4" }, { Key.FIVE, "5" }, { Key.SIX, "6" }, { Key.SEVEN, "7" },
        { Key.EIGHT, "8" }, { Key.NINE, "9" },
    }
    pcall(function()
        digit_binds[#digit_binds + 1] = { Key.NUM_ZERO, "0" }
        digit_binds[#digit_binds + 1] = { Key.NUM_ONE, "1" }
        digit_binds[#digit_binds + 1] = { Key.NUM_TWO, "2" }
        digit_binds[#digit_binds + 1] = { Key.NUM_THREE, "3" }
        digit_binds[#digit_binds + 1] = { Key.NUM_FOUR, "4" }
        digit_binds[#digit_binds + 1] = { Key.NUM_FIVE, "5" }
        digit_binds[#digit_binds + 1] = { Key.NUM_SIX, "6" }
        digit_binds[#digit_binds + 1] = { Key.NUM_SEVEN, "7" }
        digit_binds[#digit_binds + 1] = { Key.NUM_EIGHT, "8" }
        digit_binds[#digit_binds + 1] = { Key.NUM_NINE, "9" }
    end)
    for _, bind in ipairs(digit_binds) do
        if bind[1] ~= nil then
            local digit = bind[2]
            safe_bind(bind[1], {}, when_open(function()
                if SeedTyping then
                    seed_type_digit(digit)
                elseif cursor_on_seed_row() then
                    begin_seed_typing(digit)
                end
            end))
        end
    end

    log("keybinds ready (F7; type digits on seed)")
end

local function try_boot_ui()
    ExecuteInGameThread(function()
        local ok, err = pcall(ensure_preworld_ui)
        if not ok then log("ensure_preworld_ui error: " .. tostring(err)) end
    end)
end

function M.start(mod_dir)
    MOD_DIR = mod_dir
    if MOD_DIR and MOD_DIR:sub(-1) ~= "/" and MOD_DIR:sub(-1) ~= "\\" then
        MOD_DIR = MOD_DIR .. "/"
    end
    Defaults = default_state()
    State = copy_state(Defaults)
    load_from_disk()
    Open = false
    destroy_panel()
    bind_keys()

    LoopAsync(50, function()
        if Open then
            local ok, err = pcall(poll_sliders)
            if not ok then log("slider poll error: " .. tostring(err)) end
        end
        return false
    end)

    local hud = FindFirstOf("PalHUDService")
    if hud and hud:IsValid() then
        try_boot_ui()
    else
        NotifyOnNewObject("/Script/Pal.PalHUDService", function()
            try_boot_ui()
        end)
    end

    NotifyOnNewObject("/Script/Pal.PalPlayerCharacter", function()
        ExecuteInGameThread(function()
            lock_settings("PalPlayerCharacter")
        end)
    end)

    LoopAsync(2000, function()
        try_boot_ui()
        return false
    end)

    log("ready")
end

return M
