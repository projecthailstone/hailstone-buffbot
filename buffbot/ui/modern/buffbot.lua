-- Buffbot's window for the Modern pack. The script (../../init.lua) answers the tells and casts; this shows it and
-- sets it up through the script's functions (eq.Plugin("buffbot"): state, settings, spells, log, preview, set,
-- spell, move, command).
--   The top: Start / Pause, mana, the tells left this minute (the server's chat limit), and what it is doing now.
--   Queue:    who waits for what, guild members marked, a cross to take a cast off.
--   Spells:   each spell, ticked to offer it, with its menu number, a short name players can use, whether pets can
--             have it, and arrows for its place in the menu; the menu as players get it at the top.
--   Access:   who may ask, guild first, the wait between requests, a list of friends and one of players never served.
--   Settings: tells a minute, retries, memorizing into a spare gem, sitting for mana, telling far players the way.
--   Log:      what was asked and cast.
-- It also does the clicks of a memorize the script asks for (the spell book is the UI's): that runs every frame,
-- even while the window is closed.
local hud = dofile("lib/hud.lua")
local T = hud.T
local C = T.color
local KEY = "BuffbotWnd"

local P                    -- the script's functions (nil while it is not running)
local st = {}              -- its state, read each frame
local S = nil              -- its settings, read again when its rev changes
local rev = -1
local page = "queue"
local cache = { spells = nil, spellsAt = -1, log = nil, logN = -1, preview = nil }
local DOT = "  \xC2\xB7  "

local function clock(ms)
  local sec = math.max(0, math.ceil((tonumber(ms) or 0) / 1000))
  return string.format("%d:%02d", sec // 60, sec % 60)
end

local function duration(sec)
  sec = tonumber(sec) or 0
  if sec <= 0 then return "instant" end
  if sec >= 3600 then return string.format("%dh%s", sec // 3600, (sec % 3600 >= 60) and string.format("%02dm", (sec % 3600) // 60) or "") end
  if sec >= 60 then return string.format("%dm", sec // 60) end
  return sec .. "s"
end

local function icon(x, y, size, s, id, ring, alpha)
  local tex, u0, v0, u1, v1
  if id and id >= 0 then tex, u0, v0, u1, v1 = eq.SpellIcon(id) end
  T.Icon(x, y, size, s, tex, u0, v0, u1, v1, ring, { radius = 5, alpha = alpha })
end

local function caption(x, y, text) T.Text(x, y, text, C.muted, T.font.small) end

-- ---------------------------------------------------------------- the memorize the script asks for

local memDone = { token = -1, at = 0, tries = 0 }

local function memorize()
  local m = st.mem
  if not m or not m.ready then return end
  if memDone.token ~= m.token then memDone.token, memDone.at, memDone.tries = m.token, 0, 0 end
  local now = ui.GetTime()
  if now - memDone.at < 1.0 then return end
  local bs = eq.SpellBookState()
  if not bs or bs.memorizing then return end
  memDone.at = now
  local gem = m.gem - 1                       -- (the book's gems are 0-based)
  local cur = bs.gems and bs.gems[m.gem] or -1
  if cur == m.id then return end
  memDone.tries = memDone.tries + 1
  if memDone.tries > 8 then
    P.command("mem_failed")
    return
  end
  if cur ~= -1 then
    eq.SpellGemClick("CSPW_Spell" .. gem, "rightup") -- forget what the spare gem holds
    return
  end
  for _, e in ipairs(eq.SpellBook() or {}) do
    if e.id == m.id then
      eq.SpellBookMemorize(e.slot, gem)
      return
    end
  end
  P.command("mem_failed")
end

-- ---------------------------------------------------------------- the top

local function statusDot(x, y, s, on)
  local col = on and C.good or C.faint
  if on then
    local t = ui.GetTime()
    local a = 0.25 + 0.2 * math.sin(t * 3)
    ui.DrawCircleFilled(x, y, 7 * s, col[1], col[2], col[3], a)
  end
  ui.DrawCircleFilled(x, y, 4 * s, col[1], col[2], col[3], 1)
end

-- The tells this minute: a pip per tell of the budget, lit when used.
local function tellMeter(x0, y0, x1, s)
  local L = st.limiter or {}
  local budget, used = L.budget or 4, math.min(L.used or 0, L.budget or 4)
  local col = C.good
  if L.blocked and L.blocked > 0 then col = C.danger
  elseif used >= budget then col = C.danger
  elseif used >= budget - 1 then col = C.gold end
  local label
  if L.blocked and L.blocked > 0 then label = "Rate limited " .. clock(L.blocked)
  elseif (L.wait or 0) > 0 and (L.queued or 0) > 0 then label = "Next tell in " .. clock(L.wait)
  else label = string.format("Tells %d/%d this minute", L.used or 0, budget) end
  caption(x0, y0, label)
  local pip = 10 * s
  local gap = 4 * s
  local py = y0 + 18 * s
  for i = 1, budget do
    local px = x0 + (i - 1) * (pip + gap)
    if px + pip > x1 then break end
    if i <= used then
      ui.DrawRectFilled(px, py, px + pip, py + pip, col[1], col[2], col[3], 0.95, 3 * s)
    else
      ui.DrawRect(px, py, px + pip, py + pip, C.ink[1], C.ink[2], C.ink[3], 0.35, 3 * s, 1)
    end
  end
  local hit = T.Hit("##bbtells", x0, y0, x1, py + pip)
  if ui.IsItemHovered() then
    ui.SetTooltip(string.format(
      "The server lets a player send only a few tells a minute (stock EQEmu: 4, more with karma, a kick past 20).\n" ..
      "Buffbot keeps to %d%s and waits when it has used them.\n%d waiting%s%s", budget,
      (st.limiter.setting and budget < st.limiter.setting) and (" (lowered from " .. st.limiter.setting .. " after the server refused one)") or "",
      L.queued or 0, DOT .. (L.total or 0) .. " sent", (L.dropped or 0) > 0 and (DOT .. L.dropped .. " too old, dropped") or ""))
  end
  return hit
end

local function activity(x0, y0, x1, y1, s)
  T.Panel(x0, y0, x1, y1, s, { alpha = 0.55, radius = 8 })
  local pad = 10 * s
  local size = y1 - y0 - 2 * pad
  local c = st.current
  local tx = x0 + pad + size + 10 * s
  local _, th = T.TextSize("Ag", T.font.normal)
  if c then
    icon(x0 + pad, y0 + pad, size, s, c.icon, C.accent)
    local who = c.target == "pet" and (c.player .. "'s pet") or c.player
    T.Text(tx, y0 + pad - 1 * s, T.Fit(c.spell, x1 - tx - pad, T.font.normal), C.text, T.font.normal)
    T.Text(tx, y0 + pad + th + 1 * s, T.Fit("on " .. who .. (c.tries > 0 and (DOT .. "try " .. (c.tries + 1)) or ""),
      x1 - tx - pad, T.font.small), C.muted, T.font.small)
    T.Bar("buffbot.cast", tx, y1 - pad - 8 * s, x1 - pad, y1 - pad, s, c.progress or (c.phase == "settle" and 1 or 0),
      C.cast, { noTrail = true, radius = 3 })
  elseif st.mem then
    icon(x0 + pad, y0 + pad, size, s, -1, C.gold)
    T.Text(tx, y0 + pad - 1 * s, "Memorizing " .. st.mem.name, C.text, T.font.normal)
    T.Text(tx, y0 + pad + th + 1 * s, "into gem " .. st.mem.gem .. (st.mem.ready and "" or DOT .. "sitting down"),
      C.muted, T.font.small)
  else
    icon(x0 + pad, y0 + pad, size, s, -1, nil, 0.5)
    local line, sub
    if not st.running then
      line, sub = "Paused", "Tells are not answered. Press Start."
    elseif (st.queued or 0) > 0 then
      local w = st.queue[1] and st.queue[1].why
      line, sub = "Waiting", w and ("first in line: " .. w) or "for the next cast"
    else
      line, sub = "Ready for requests", st.sitting and "sitting, regaining mana" or "players send a tell: buffs"
    end
    T.Text(tx, y0 + pad - 1 * s, line, C.text, T.font.normal)
    T.Text(tx, y0 + pad + th + 1 * s, T.Fit(sub, x1 - tx - pad, T.font.small), C.muted, T.font.small)
  end
end

local function top(x, y, w, s)
  local pad = 12 * s
  local x1 = x + w - pad
  -- status and the switch
  statusDot(x + pad + 5 * s, y + 14 * s, s, st.running)
  T.Text(x + pad + 16 * s, y + 6 * s, st.running and "Running" or "Paused", st.running and C.good or C.muted,
    T.font.normal)
  local sub = (st.zone or "") .. DOT .. string.format("%d casts, %d players", st.stats.casts or 0, st.stats.players or 0)
  T.Text(x + pad + 16 * s, y + 24 * s, T.Fit(sub, w - 160 * s, T.font.small), C.faint, T.font.small)
  if T.Button("##bbtoggle", x1 - 96 * s, y + 6 * s, x1, y + 34 * s, s, st.running and "Pause" or "Start",
      { primary = not st.running, tooltip = st.running and "Stop answering tells (the queue is cleared)" or
        "Answer tells and cast (/buffbot on)" }) then
    P.command("toggle")
  end
  -- mana and tells
  local ry = y + 46 * s
  local mid = x + pad + (w - 2 * pad) * 0.5
  caption(x + pad, ry, "Mana" .. (st.sitting and "  (sitting)" or ""))
  T.Bar("buffbot.mana", x + pad, ry + 18 * s, mid - 12 * s, ry + 28 * s, s, (st.mana or 0) / 100, C.mana,
    { right = string.format("%d%%", st.mana or 0), radius = 3 })
  tellMeter(mid + 4 * s, ry, x1, s)
  -- what it is doing
  activity(x + pad, ry + 40 * s, x1, ry + 40 * s + 56 * s, s)
  return ry + 40 * s + 56 * s + 10 * s - y
end

-- ---------------------------------------------------------------- tabs

local TABS = { { "queue", "Queue" }, { "spells", "Spells" }, { "access", "Access" }, { "settings", "Settings" },
  { "log", "Log" } }

local function tabs(x, y, w, s)
  local pad = 12 * s
  local cx = x + pad
  local h = 26 * s
  for _, t in ipairs(TABS) do
    local label = t[2]
    if t[1] == "queue" and (st.queued or 0) > 0 then label = label .. " " .. st.queued end
    local tw = T.TextSize(label, T.font.small) + 18 * s
    local on = page == t[1]
    if T.Hit("##bbtab" .. t[1], cx, y, cx + tw, y + h) then page = t[1] end
    local hovered = ui.IsItemHovered()
    if on then
      ui.DrawRectFilled(cx, y, cx + tw, y + h, C.accent[1], C.accent[2], C.accent[3], 0.16, 6 * s)
      ui.DrawLine(cx + 6 * s, y + h, cx + tw - 6 * s, y + h, C.accent[1], C.accent[2], C.accent[3], 1, 2 * s)
    elseif hovered then
      ui.DrawRectFilled(cx, y, cx + tw, y + h, C.ink[1], C.ink[2], C.ink[3], 0.06, 6 * s)
    end
    local _, th = T.TextSize("Ag", T.font.small)
    T.Text(cx + tw / 2, y + (h - th) / 2, label, on and C.text or C.muted, T.font.small, "center")
    cx = cx + tw + 4 * s
  end
  ui.DrawLine(x + pad, y + h + 1 * s, x + w - pad, y + h + 1 * s, C.separator[1], C.separator[2], C.separator[3],
    C.separator[4] or 0.5, 1)
  return h + 8 * s
end

-- ---------------------------------------------------------------- queue

local function badge(x, y, text, col, s)
  local tw, th = T.TextSize(text, T.font.small)
  ui.DrawRectFilled(x, y, x + tw + 10 * s, y + th + 2 * s, col[1], col[2], col[3], 0.22, 4 * s)
  T.Text(x + 5 * s, y + 1 * s, text, col, T.font.small)
  return tw + 10 * s
end

local function queuePage(w, s)
  local rows = st.queue or {}
  if #rows == 0 then
    ui.Dummy(w, 10 * s)
    local x0, y0 = ui.GetCursorScreenPos()
    T.Text(x0 + w / 2, y0, "Nobody is waiting.", C.muted, T.font.normal, "center")
    T.Text(x0 + w / 2, y0 + 22 * s, st.running and "Players send a tell (\"buffs\") to see the menu." or
      "Press Start to answer tells.", C.faint, T.font.small, "center")
    ui.Dummy(w, 50 * s)
    return
  end
  local rowH = 40 * s
  local _, th = T.TextSize("Ag", T.font.normal)
  for i, r in ipairs(rows) do
    local x0, y0 = ui.GetCursorScreenPos()
    local x1, y1 = x0 + w - 4 * s, y0 + rowH
    local now = st.current and st.current.id == r.id
    ui.DrawRectFilled(x0, y0, x1, y1, C.inset[1], C.inset[2], C.inset[3], (C.inset[4] or 1) * 0.7, 6 * s)
    if now then ui.DrawRect(x0, y0, x1, y1, C.accent[1], C.accent[2], C.accent[3], 0.7, 6 * s, 1.2 * s) end
    icon(x0 + 6 * s, y0 + 6 * s, rowH - 12 * s, s, r.icon, now and C.accent or nil, r.waiting and 0.55 or 1)
    local tx = x0 + rowH + 4 * s
    local who = r.target == "pet" and (r.player .. "'s pet") or r.player
    local bx = tx
    if r.priority > 0 then bx = bx + badge(tx, y0 + 5 * s, "GUILD", C.gold, s) + 6 * s end
    T.Text(bx, y0 + 4 * s, T.Fit(who, x1 - bx - 40 * s, T.font.normal), C.text, T.font.normal)
    local sub = r.label
    if now then sub = sub .. DOT .. "casting"
    elseif r.waiting and r.why then sub = sub .. DOT .. "waiting: " .. r.why end
    if r.tries > 0 then sub = sub .. DOT .. "retry " .. r.tries end
    T.Text(tx, y0 + 6 * s + th, T.Fit(sub, x1 - tx - 40 * s, T.font.small), r.waiting and C.gold or C.muted,
      T.font.small)
    if T.Button("##bbcancel" .. r.id, x1 - 30 * s, y0 + 9 * s, x1 - 8 * s, y1 - 9 * s, s, "x",
        { tooltip = "Take this cast off the queue" }) then
      P.command("cancel", r.id)
    end
    ui.Dummy(w, rowH)
    if i < #rows then ui.Dummy(w, 2 * s) end
  end
  ui.Dummy(w, 6 * s)
  local x0, y0 = ui.GetCursorScreenPos()
  if T.Button("##bbclear", x0, y0, x0 + 110 * s, y0 + 26 * s, s, "Clear queue") then P.command("clear") end
  ui.Dummy(w, 30 * s)
end

-- ---------------------------------------------------------------- spells

local function refreshSpells(force)
  local now = ui.GetTime()
  if force or not cache.spells or now - cache.spellsAt > 1.0 or cache.rev ~= st.rev then
    cache.spells = P.spells() or {}
    cache.preview = P.preview() or {}
    cache.spellsAt, cache.rev = now, st.rev
  end
end

local filter = "offered"
local FILTERS = { { "offered", "Offered" }, { "usable", "Can offer" }, { "all", "All" } }

local function wrapText(text, color)
  ui.PushTextWrapPos(0)
  ui.TextColored(color[1], color[2], color[3], color[4] or 1, text)
  ui.PopTextWrapPos()
end

local function spellsPage(w, s)
  refreshSpells(false)
  -- the menu as players get it
  local x0, y0 = ui.GetCursorScreenPos()
  caption(x0, y0, "What players see when they ask")
  ui.Dummy(w, 18 * s)
  for _, p in ipairs(cache.preview or {}) do wrapText(p, C.text) end
  ui.Dummy(w, 6 * s)
  -- the filter
  x0, y0 = ui.GetCursorScreenPos()
  local cx = x0
  for _, f in ipairs(FILTERS) do
    local tw = T.TextSize(f[2], T.font.small) + 16 * s
    if T.Button("##bbf" .. f[1], cx, y0, cx + tw, y0 + 22 * s, s, f[2], { primary = filter == f[1] }) then
      filter = f[1]
    end
    cx = cx + tw + 4 * s
  end
  if T.Button("##bbrefresh", x0 + w - 84 * s, y0, x0 + w - 4 * s, y0 + 22 * s, s, "Refresh",
      { tooltip = "Read the gems and the spell book again" }) then
    P.command("refresh")
    refreshSpells(true)
  end
  ui.Dummy(w, 28 * s)
  local rowH = 44 * s
  local shown = 0
  local _, th = T.TextSize("Ag", T.font.normal)
  for i, e in ipairs(cache.spells or {}) do
    local show = filter == "all" or (filter == "usable" and e.ok) or (filter == "offered" and e.offer)
    if show then
      shown = shown + 1
      ui.PushID("bbsp" .. i)
      local rx, ry = ui.GetCursorScreenPos()
      local rx1 = rx + w - 4 * s
      ui.DrawRectFilled(rx, ry, rx1, ry + rowH, C.inset[1], C.inset[2], C.inset[3], (C.inset[4] or 1) * 0.6, 6 * s)
      -- the offer switch
      ui.SetCursorScreenPos(rx + 6 * s, ry + (rowH - 20 * s) / 2)
      if not e.ok then ui.BeginDisabled(true) end
      local v, ch = ui.Checkbox("##offer", e.offer and e.ok)
      if ch then P.spell(e.name, "offer", v) cache.spellsAt = -1 end
      if not e.ok then ui.EndDisabled() end
      if ui.IsItemHovered() then
        ui.SetTooltip(e.ok and "Offer this spell" or ("Can't be offered: " .. (e.why or "")))
      end
      local ix = rx + 34 * s
      icon(ix, ry + 6 * s, rowH - 12 * s, s, e.icon, e.number and C.accent or nil, e.ok and 1 or 0.4)
      local tx = ix + rowH - 4 * s
      local bx = tx
      if e.number then bx = bx + badge(tx, ry + 5 * s, tostring(e.number), C.accent, s) + 6 * s end
      local right = 210 * s
      T.Text(bx, ry + 4 * s, T.Fit(e.name, rx1 - right - bx, T.font.normal), e.ok and C.text or C.faint, T.font.normal)
      local sub
      if e.gem then sub = "gem " .. e.gem elseif e.book then sub = "book" else sub = "?" end
      sub = sub .. DOT .. e.mana .. " mana" .. DOT .. duration(e.duration)
      if not e.ok then sub = e.why or "" end
      if e.group_only and e.ok then sub = sub .. DOT .. "group members only" end
      if e.ok and not e.gem and e.book and not (S and S.memorize) then sub = sub .. DOT .. "memorizing is off" end
      T.Text(tx, ry + 6 * s + th, T.Fit(sub, rx1 - right - tx, T.font.small), C.muted, T.font.small)
      -- alias, pets, order
      ui.SetCursorScreenPos(rx1 - right + 4 * s, ry + (rowH - 22 * s) / 2)
      ui.SetNextItemWidth(70 * s)
      local text, tch = ui.InputTextWithHint("##alias", "short", e.alias or "", 13)
      if tch then P.spell(e.name, "alias", text) cache.spellsAt = ui.GetTime() + 0.5 end
      if ui.IsItemHovered() then ui.SetTooltip("A short name for the menu and for asking (\"buff sow\")") end
      ui.SameLine()
      if not e.can_pets then ui.BeginDisabled(true) end
      local pv, pch = ui.Checkbox("Pets", e.pets and e.can_pets)
      if pch then P.spell(e.name, "pets", pv) cache.spellsAt = -1 end
      if not e.can_pets then ui.EndDisabled() end
      if ui.IsItemHovered() then ui.SetTooltip("Players may ask for it on their pet (\"pet 1\")") end
      local ax = rx1 - 46 * s
      if T.Button("##up", ax, ry + 6 * s, ax + 20 * s, ry + rowH / 2 - 1 * s, s, "^", { tooltip = "Earlier in the menu" }) then
        P.move(e.name, -1) cache.spellsAt = -1
      end
      if T.Button("##dn", ax, ry + rowH / 2 + 1 * s, ax + 20 * s, ry + rowH - 6 * s, s, "v", { tooltip = "Later in the menu" }) then
        P.move(e.name, 1) cache.spellsAt = -1
      end
      ui.SetCursorScreenPos(rx, ry + rowH)
      ui.Dummy(w, 3 * s)
      ui.PopID()
    end
  end
  if shown == 0 then
    ui.Dummy(w, 8 * s)
    local x, y = ui.GetCursorScreenPos()
    T.Text(x + w / 2, y, filter == "offered" and "Nothing offered yet: tick spells under \"Can offer\"." or
      "No spells found. Memorize your buffs, then Refresh.", C.muted, T.font.small, "center")
    ui.Dummy(w, 24 * s)
  end
end

-- ---------------------------------------------------------------- the settings pages

local LABEL_W = 170

local function field(text, s, tip)
  local cx, cy = ui.GetCursorPos()
  ui.SetCursorPos(cx, cy + 3 * s)
  ui.TextColored(C.muted[1], C.muted[2], C.muted[3], 1, text)
  if tip and ui.IsItemHovered() then ui.SetTooltip(tip) end
  ui.SameLine(LABEL_W * s)
  ui.SetCursorPos(LABEL_W * s, cy) -- (the control level with the label's line)
end

local function heading(text, s)
  ui.Dummy(1, 6 * s)
  ui.TextColored(C.heading[1], C.heading[2], C.heading[3], 1, text)
  ui.Dummy(1, 2 * s)
end

local function slider(id, key, lo, hi, fmt, s, w)
  ui.SetNextItemWidth((w or 200) * s)
  local v, ch = ui.SliderInt(id, S[key] or lo, lo, hi, fmt and fmt(S[key] or lo) or nil)
  if ch then P.set(key, v) S[key] = v end
end

local function check(label, key, tip)
  local v, ch = ui.Checkbox(label, S[key] == true)
  if ch then P.set(key, v) S[key] = v end
  if tip and ui.IsItemHovered() then ui.SetTooltip(tip) end
end

local edits = {}
local function textSetting(id, key, hint, s, w)
  ui.SetNextItemWidth((w or 260) * s)
  if edits[key] == nil then edits[key] = S[key] or "" end
  local text, ch = ui.InputTextWithHint(id, hint, edits[key], 400)
  if ch then
    edits[key] = text
    P.set(key, text)
  end
end

local WHO = { { "everyone", "Everyone" }, { "guild", "My guild" }, { "group", "My group" }, { "list", "Friends list" } }

local function accessPage(w, s)
  heading("Who may ask", s)
  field("Buff", s, "Anyone else who sends a tell is told once (every ten minutes) that they can't")
  ui.SetNextItemWidth(200 * s)
  local cur = "Everyone"
  for _, o in ipairs(WHO) do if o[1] == S.who then cur = o[2] end end
  if ui.BeginCombo("##bbwho", cur) then
    for _, o in ipairs(WHO) do
      if ui.Selectable(o[2], o[1] == S.who) then P.set("who", o[1]) S.who = o[1] end
    end
    ui.EndCombo()
  end
  field("Guild first", s, "Members of your own guild go ahead of everyone else in the queue")
  check("##bbguild", "guild_first")
  if not st.guild then
    ui.SameLine()
    ui.TextColored(C.faint[1], C.faint[2], C.faint[3], 1, "(you are in no guild)")
  end
  field("Wait between requests", s, "How long a player waits before asking for more (the menu is always free)")
  slider("##bbcool", "cooldown", 0, 300, function(v) return v == 0 and "none" or (v .. " s") end, s)
  heading("Lists", s)
  field("Friends", s, "Names that may always ask, whatever \"Buff\" says (spaces or commas between)")
  textSetting("##bbwhite", "whitelist", "names, also allowed", s)
  field("Never buff", s, "Names whose tells are ignored, without an answer")
  textSetting("##bbblack", "blacklist", "names, ignored", s)
  heading("Queue", s)
  field("Casts in the queue", s, "Requests past this are told the queue is full")
  slider("##bbmaxq", "max_queue", 5, 200, nil, s)
  field("Casts per player", s)
  slider("##bbmaxp", "max_per_player", 1, 30, nil, s)
  field("Hold for players away", s, "A cast whose target is out of range or out of the zone waits this long")
  slider("##bbhold", "hold", 30, 600, function(v) return clock(v * 1000) end, s)
end

local function settingsPage(w, s)
  heading("Tells", s)
  field("Tells a minute", s, "Stock EQEmu allows 4 a minute (Chat:MinimumMessagesPerInterval), more with karma up " ..
    "to 12. Every tell past the server's number is refused, and 20 in a minute disconnects you. Keep it at 4 " ..
    "unless your server allows more.")
  slider("##bbtells", "tells", 1, 12, function(v) return v .. (v > 4 and "  (above stock)" or "") end, s)
  if st.limiter and st.limiter.budget < (S.tells or 4) then
    ui.SameLine()
    if ui.SmallButton("Reset##bbbudget") then P.command("reset_budget") end
    if ui.IsItemHovered() then
      ui.SetTooltip("The server refused a tell, so Buffbot lowered itself to " .. st.limiter.budget .. ". Reset goes back to " .. S.tells .. ".")
    end
  end
  field("Tell far players the way", s, "A player out of range or in another zone gets one tell (a minute at most) " ..
    "with your zone and location")
  check("##bbfar", "greet_far")
  ui.SameLine()
  ui.TextColored(C.faint[1], C.faint[2], C.faint[3], 1, st.where or "")
  heading("Casting", s)
  field("Retries", s, "Tries again after a fizzle or an interruption")
  slider("##bbretry", "retries", 0, 5, nil, s)
  field("Sit for mana", s, "Sits down while nothing is waiting (casting stands you up)")
  check("##bbsit", "sit")
  heading("Memorizing", s)
  field("Memorize on demand", s, "A spell asked for that is only in your book is memorized into the spare gem. " ..
    "Casting stops while it memorizes.")
  check("##bbmem", "memorize")
  field("Spare gem", s, "The gem memorizing uses; what it holds is forgotten. Last gem when 0.")
  slider("##bbgem", "spare_gem", 0, 12, function(v) return v == 0 and "last gem" or ("gem " .. v) end, s)
end

local KIND = { ok = "good", fail = "danger", warn = "gold", ask = "accent", info = "muted" }

local function logPage(w, s)
  if cache.logN ~= st.log_n or not cache.log or ui.GetTime() - (cache.logAt or 0) > 2 then
    cache.log, cache.logN, cache.logAt = P.log() or {}, st.log_n, ui.GetTime()
  end
  local x0, y0 = ui.GetCursorScreenPos()
  if T.Button("##bbclearlog", x0 + w - 84 * s, y0, x0 + w - 4 * s, y0 + 22 * s, s, "Clear") then
    P.command("clear_log")
    cache.log = nil
  end
  ui.Dummy(w, 26 * s)
  if not cache.log or #cache.log == 0 then
    ui.TextColored(C.faint[1], C.faint[2], C.faint[3], 1, "Nothing yet.")
    return
  end
  for _, e in ipairs(cache.log) do
    ui.TextColored(C.faint[1], C.faint[2], C.faint[3], 1, e.t)
    ui.SameLine()
    local c = C[KIND[e.kind] or "muted"] or C.muted
    wrapText(e.text, c)
  end
end

-- ---------------------------------------------------------------- the window

local function body(x, y, w, h, s)
  local used = top(x, y, w, s)
  local ty = y + used
  ty = ty + tabs(x, ty, w, s)
  local pad = 12 * s
  ui.SetCursorScreenPos(x + pad, ty)
  ui.BeginChild("##bbpage", w - 2 * pad, y + h - ty - 6 * s, false)
  local cw = ui.GetContentRegionAvail()
  if page == "queue" then queuePage(cw, s)
  elseif page == "spells" then spellsPage(cw, s)
  elseif page == "access" then accessPage(cw, s)
  elseif page == "settings" then settingsPage(cw, s)
  else logPage(cw, s) end
  ui.EndChild()
end

ui.window("Buffbot", function()
  P = eq.Plugin("buffbot")
  if not P or not eq.InGame() then return end
  st = P.state() or {}
  st.stats = st.stats or {}
  memorize()
  if not st.open then return end
  if st.rev ~= rev or not S then
    S = P.settings()
    rev = st.rev
    edits = {}
  end
  if not S then return end
  hud.Dialog(KEY, "Buffbot", {
    shown = true,
    keepTitle = true,
    size = function() return 480, 620 end,
    resizable = { 420, 480 },
    place = function(W, H, w, h) return W - w - 60, (H - h) / 2 end,
    onClose = function() P.command("close") end,
  }, body)
end)
