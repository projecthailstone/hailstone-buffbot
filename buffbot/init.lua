-- Buffbot for Hailstone: players send a tell, the bot tells them what it offers, and casts what they pick on them
-- or their pet. The bot stays in one place; players come to it.
--
--   A tell "buffs" (or anything it does not understand) gets the menu: "Buffs: 1 Virtue, 2 Temperance, ...".
--   "buff 1 3", "buff all", "buff virtue", "pet 1", "pet all", "... force", "cancel", "where", "queue".
--
-- Tells are few on a stock server (lib/limiter.lua: 4 a minute, a kick past 20), so the bot says as little as it can:
-- one answer per request, nothing when the buffs simply land, one line at the end when some did not.
-- Guild members of the bot's own guild go first when the owner wants that (lib/queue.lua). A spell asked for that is
-- only in the book is memorized into the spare gem (the window does the clicks: memorizing is the spell book's).
-- When nothing waits, the bot sits to regain mana.
--
-- The window (opens with the script; /buffbot, or the EQ menu's Plugins > Buffbot): Start / Pause, mana, the cast
-- going on, the queue, the tells left this minute, and pages for the spells, who may ask, the settings and a log.
--
-- /buffbot [show | on | off | clear | menu]
-- Settings are kept per server and character in scripts/config/buffbot/.
local mq = require('mq')
local hs = require('hailstone')
local limiter = require('lib.limiter')
local request = require('lib.request')
local menu = require('lib.menu')
local queue = require('lib.queue')
local catalog = require('lib.catalog')

local TICK_MS = 50
local GEMS_MS = 1000
local BOOK_MS = 15000
local BOOK_SIZE = 720
local REPLY_CAP, REPLY_CAP_MS = 4, 300000   -- answers to one player in five minutes, at most
local FAR_EVERY_MS = 60000                  -- "come to me" to one player, at most once a minute
local SETTLE_MS = 400                       -- lines about a cast that come just after it ends
local CAST_START_MS = 1500                  -- a cast that has not started by then did not
local MEM_TIMEOUT_MS = 30000
local RECOVER_MS = 2500                     -- the time between two casts, for the wait the bot tells players

local DEFAULTS = {
  tells = 4, cooldown = 60, who = "everyone", guild_first = true, whitelist = "", blacklist = "",
  max_queue = 40, max_per_player = 12, hold = 120, retries = 2, memorize = true, spare_gem = 0, sit = true,
  greet_far = true, spells = {}, order = {},
}
local WHO = { everyone = true, guild = true, group = true, list = true }
local LIMITS = { tells = { 1, limiter.HARD_MAX }, cooldown = { 0, 600 }, max_queue = { 5, 200 },
  max_per_player = { 1, 30 }, hold = { 30, 600 }, retries = { 0, 5 }, spare_gem = { 0, 12 } }

local S = {}
local function defaults()
  S = {}
  for k, v in pairs(DEFAULTS) do
    if type(v) == "table" then S[k] = {} else S[k] = v end
  end
end
defaults()

local running = false
local open = true
local paths = nil
local settings_dirty = nil
local rev = 1

local L = limiter.new({ budget = S.tells })
local Q = queue.new({})
local log = {}            -- newest last: { t, text, kind }
local stats = { casts = 0, failed = 0, players = {}, nplayers = 0, since = os.time() }

local function say(text) hs.chat('[Buffbot] ' .. text, 15) end

local function add_log(text, kind)
  log[#log + 1] = { t = os.date("%H:%M:%S"), text = text, kind = kind or "info" }
  while #log > 200 do table.remove(log, 1) end
end

-- ---------------------------------------------------------------- settings

local function clean(s) return (tostring(s or ""):gsub("[^%w_%-]", "_")) end

local function words_set(text)
  local out = {}
  for w in tostring(text or ""):lower():gmatch("[^%s,;]+") do out[w] = true end
  return out
end
local white, black = {}, {}

local function apply()
  limiter.configure(L, { budget = S.tells })
  queue.configure(Q, { cooldown_ms = S.cooldown * 1000, max_queue = S.max_queue, max_per_player = S.max_per_player,
    hold_ms = S.hold * 1000 })
  white, black = words_set(S.whitelist), words_set(S.blacklist)
end

local function load_all()
  local server = mq.TLO.EverQuest.Server() or ""
  local char = mq.TLO.Me.Name() or ""
  if server == "" or char == "" then return end
  local base = "buffbot/" .. clean(server) .. "_" .. clean(char)
  if paths and paths.base == base then return end
  paths = { base = base, settings = base .. ".lua" }
  defaults()
  local chunk = loadfile(paths.settings)
  local ok, t = false, nil
  if chunk then ok, t = pcall(chunk) end
  if ok and type(t) == "table" then
    for k, v in pairs(DEFAULTS) do
      if type(t[k]) == type(v) then S[k] = t[k] end
    end
  end
  if not WHO[S.who] then S.who = DEFAULTS.who end
  apply()
  rev = rev + 1
end

local function changed()
  settings_dirty = mq.gettime()
  rev = rev + 1
end

local function save_due(now)
  if paths and settings_dirty and now - settings_dirty > 1500 then
    mq.pickle(paths.settings, S)
    settings_dirty = nil
  end
end

local function set(k, value)
  local d = DEFAULTS[k]
  if d == nil or type(d) == "table" or type(value) ~= type(d) then return false end
  if k == "who" and not WHO[value] then return false end
  if LIMITS[k] then value = math.max(LIMITS[k][1], math.min(LIMITS[k][2], math.floor(value))) end
  S[k] = value
  apply()
  changed()
  return true
end

-- ---------------------------------------------------------------- the spells the bot has

local spells = {}         -- name -> { id, name, icon, gem, book (1-based), target_type, beneficial, range, ... }
local info_cache = {}     -- name -> the spell's own data (read once)
local gems_at, book_at = -1e9, -1e9
local book_names = {}     -- name -> book index

local function spell_info(name)
  local c = info_cache[name]
  if c then return c end
  local sp = mq.TLO.Spell(name)
  local id = sp.ID()
  if not id then return nil end
  c = {
    id = id, name = name, icon = sp.SpellIcon() or -1, target_type = sp.TargetType() or "",
    beneficial = sp.Beneficial() == true, range = tonumber(sp.Range()) or 0, ae_range = tonumber(sp.AERange()) or 0,
    mana = tonumber(sp.Mana()) or 0, cast_ms = math.floor((tonumber(sp.CastTime()) or 0) * 1000),
    duration_ms = (tonumber(sp.Duration.TotalSeconds()) or 0) * 1000,
  }
  info_cache[name] = c
  return c
end

local function read_book(now)
  book_at = now
  book_names = {}
  for i = 1, BOOK_SIZE do
    local n = mq.TLO.Me.Book(i).Name()
    if n and n ~= "" then book_names[n] = i end
  end
end

local function read_spells(now, force)
  if force or now - book_at > BOOK_MS then read_book(now) end
  gems_at = now
  local out = {}
  local function put(name)
    if out[name] then return out[name] end
    local base = spell_info(name)
    if not base then return nil end
    local e = {}
    for k, v in pairs(base) do e[k] = v end
    out[name] = e
    return e
  end
  for name, i in pairs(book_names) do
    local e = put(name)
    if e then e.book = i end
  end
  local n = tonumber(mq.TLO.Me.NumGems()) or 0
  for g = 1, n do
    local name = mq.TLO.Me.Gem(g).Name()
    if name and name ~= "" then
      local e = put(name)
      if e then e.gem = g end
    end
  end
  spells = out
  local added = false
  for name, e in pairs(spells) do
    if not S.spells[name] then
      S.spells[name] = catalog.default_entry(e)
      added = true
    end
  end
  local merged = catalog.merge_order(S.order, spells)
  if #merged ~= #S.order then added = true end
  S.order = merged
  if added then changed() end
end

-- ---------------------------------------------------------------- who is asking

local me_low = ""

local function my_guild()
  local g = mq.TLO.Me.Guild()
  return g and tonumber(g) or nil
end

local function in_group(low)
  local n = tonumber(mq.TLO.Group.Members()) or 0
  for i = 1, n do
    local name = mq.TLO.Group.Member(i).Name()
    if name and name:lower() == low then return true end
  end
  return false
end

-- The player's spawn here: { id, name, distance, guild, pet } or nil (not in this zone).
local function find_player(name)
  local sp = mq.TLO.Spawn('pc =' .. name)
  local id = sp.ID()
  if not id or id == 0 then return nil end
  local pet = sp.Pet.ID()
  return {
    id = id, name = sp.CleanName() or name, distance = tonumber(sp.Distance()) or 9999,
    guild = tonumber(sp.Guild() or ""), pet = (pet and pet ~= 0) and pet or nil,
  }
end

local function is_npc(name)
  local id = mq.TLO.Spawn('npc =' .. name).ID()
  return id ~= nil and id ~= 0
end

local function same_guild(p)
  local g = my_guild()
  return g ~= nil and p and p.guild ~= nil and p.guild == g
end

-- May this player ask? ok, the reason to tell them when not.
local function allowed(name, p)
  local low = name:lower()
  if black[low] then return false, nil end
  if S.who == "everyone" then return true end
  if white[low] then return true end
  if S.who == "guild" then return same_guild(p), "Sorry, I only buff my guild." end
  if S.who == "group" then return in_group(low), "Sorry, I only buff my group." end
  return false, "Sorry, I only buff friends."
end

local function where_text()
  local zone = mq.TLO.Zone.Name() or "?"
  local y, x = tonumber(mq.TLO.Me.Y()) or 0, tonumber(mq.TLO.Me.X()) or 0
  return string.format("I'm in %s at loc %d, %d.", zone, math.floor(y + 0.5), math.floor(x + 0.5))
end

-- ---------------------------------------------------------------- answering

local replies = {}        -- low -> { send times }
local far_told = {}       -- low -> when they were last told where the bot is
local denied_told = {}    -- low -> when
local unknown_told = {}   -- low -> when they last got the menu for words the bot did not understand
local menu_page = {}      -- low -> the page they saw last
local echoes = {}         -- the times of tells the bot sent that the server has not echoed yet

-- One answer to a player, if they have not had too many lately (a spammer, or another bot answering the bot).
local function reply(to, text, now, opts)
  local low = to:lower()
  local r = replies[low] or {}
  local keep = {}
  for _, t in ipairs(r) do if now - t < REPLY_CAP_MS then keep[#keep + 1] = t end end
  if #keep >= REPLY_CAP and not (opts and opts.must) then
    replies[low] = keep
    add_log("not answering " .. to .. " (too many answers lately)", "warn")
    return false
  end
  keep[#keep + 1] = now
  replies[low] = keep
  limiter.push(L, to, text, now, opts)
  return true
end

local function eta_text(ahead)
  if ahead <= 0 then return "you're next" end
  local sec = 0
  for i, j in ipairs(queue.list(Q)) do
    if i > ahead then break end
    local e = spells[j.spell]
    sec = sec + ((e and e.cast_ms or 3000) + RECOVER_MS) / 1000
  end
  if sec < 60 then return string.format("%d ahead, ~%ds", ahead, math.floor(sec + 0.5)) end
  return string.format("%d ahead, ~%dm", ahead, math.floor(sec / 60 + 0.5))
end

local function offers_for(low)
  return catalog.offers(spells, S.spells, S.order, S.memorize, in_group(low))
end

local function send_menu(who, page, now)
  local low = who:lower()
  local pages = menu.pages(offers_for(low), L.max_len, { guild_first = S.guild_first and S.who ~= "guild" and
    my_guild() ~= nil })
  if page > #pages then page = 1 end
  menu_page[low] = page
  reply(who, pages[page], now, { key = "menu" })
end

local function far_text(p)
  if p then return "You're too far away. " .. where_text() end
  return where_text() .. " Come see me for buffs."
end

local function tell_far(who, p, now, extra)
  local low = who:lower()
  if far_told[low] and now - far_told[low] < FAR_EVERY_MS then return false end
  far_told[low] = now
  reply(who, far_text(p) .. (extra or ""), now, { key = "far" })
  return true
end

local function names(list)
  local out = {}
  for _, o in ipairs(list) do out[#out + 1] = menu.label(o) end
  return table.concat(out, ", ")
end

local current = nil       -- the cast going on: { job, phase, at, gem, lines = {} }

local function ask_buffs(who, p, r, now)
  local low = who:lower()
  local offers = offers_for(low)
  local chosen, unknown = request.resolve(r.picks, r.all, offers)
  if #chosen == 0 then
    if r.maybe and unknown_told[low] and now - unknown_told[low] < 120000 then return end
    unknown_told[low] = now
    send_menu(who, 1, now)
    return
  end
  local items, fresh, nopet = {}, {}, {}
  for _, o in ipairs(chosen) do
    local target, tid = "self", p.id
    if r.cmd == "pet" then
      target, tid = "pet", p.pet
      if not o.pets then nopet[#nopet + 1] = o end
    end
    if r.cmd == "pet" and (not tid or not o.pets) then
      -- (told below)
    elseif not r.force and queue.fresh(Q, low, target, o.name, now) > 0 then
      fresh[#fresh + 1] = o
    else
      items[#items + 1] = { spell = o.name, target = target, target_id = tid }
    end
  end
  -- the wait between requests (what is still on them is said without it: that asks nothing of the bot)
  local wait = queue.cooldown(Q, low, now)
  if #items > 0 and wait > 0 and queue.count(Q, low) == 0 then
    reply(who, string.format("Please wait %ds before asking again.", math.ceil(wait / 1000)), now, { key = "wait" })
    return
  end
  local prio = (S.guild_first and same_guild(p)) and 1 or 0
  local added, skipped = queue.add(Q, who, prio, items, now)
  if #added > 0 then
    queue.touch(Q, low, now)
    if not stats.players[low] then stats.players[low] = true stats.nplayers = stats.nplayers + 1 end
    add_log(string.format("%s asked for %s%s", who, r.cmd == "pet" and "their pet: " or "", names(chosen)), "ask")
  end
  local parts = {}
  local range = 0
  for _, j in ipairs(added) do
    local e = spells[j.spell]
    range = math.max(range, e and e.range or 0)
  end
  local dist = p.distance
  if r.cmd == "pet" and p.pet then dist = tonumber(mq.TLO.Spawn('id ' .. p.pet).Distance()) or dist end
  if #added > 0 and range > 0 and dist > range then
    far_told[low] = now
    parts[#parts + 1] = far_text(p) .. string.format(" I'll hold your buffs for %dm.", math.max(1, S.hold // 60))
  elseif #added > 0 then
    local ahead = queue.ahead(Q, low) -- (the cast going on is still in the queue)
    if ahead > 0 then parts[#parts + 1] = string.format("Queued %d (%s).", #added, eta_text(ahead)) end
  end
  if r.cmd == "pet" and not p.pet then parts[#parts + 1] = "I don't see your pet." end
  if p.pet and #nopet > 0 then parts[#parts + 1] = "Not for pets: " .. names(nopet) .. "." end
  if #fresh > 0 then
    parts[#parts + 1] = string.format("Still on you: %s (add 'force' to recast).", names(fresh))
  end
  local full = 0
  for _, sk in ipairs(skipped) do if sk.why == "full" then full = full + 1 end end
  if full > 0 then parts[#parts + 1] = "My queue is full, ask again soon." end
  if #unknown > 0 and not r.maybe then parts[#parts + 1] = "I don't have: " .. table.concat(unknown, " ") .. "." end
  if #parts > 0 then reply(who, table.concat(parts, " "), now, { key = "ask" }) end
end

local function on_tell(_, who, text)
  if not running or not who then return end
  who = who:gsub("^%s+", ""):gsub("%s+$", "")
  local low = who:lower()
  if low == "" or low == me_low or who:find(" ") then return end
  -- what looks like an answer of a bot's (another buffbot answering this one) is not a request
  local t = tostring(text or "")
  if t:match("^Buffs: ") or t:match("^More: ") or t:match("^Sorry") or t:match("^Queued ") or t:match("^I'm in ") then
    return
  end
  local now = mq.gettime()
  local p = find_player(who)
  if not p and is_npc(who) then return end
  if black[low] then return end
  if not p then
    -- not in this zone, so their guild cannot be read: where to find the bot (who may ask is checked when they come)
    local r = request.parse(t)
    if r.cmd == "cancel" then
      queue.cancel(Q, low)
      limiter.drop_for(L, who)
    elseif S.greet_far then
      tell_far(who, nil, now)
    end
    return
  end
  local ok, why = allowed(who, p)
  if not ok then
    if why and (not denied_told[low] or now - denied_told[low] > 600000) then
      denied_told[low] = now
      reply(who, why, now, { key = "denied" })
    end
    return
  end
  local r = request.parse(t)
  if r.cmd == "cancel" then
    local n = queue.cancel(Q, low)
    limiter.drop_for(L, who)
    if n > 0 then
      reply(who, string.format("Cancelled %d.", n), now, { key = "ask" })
      add_log(who .. " cancelled " .. n, "ask")
    end
    return
  end
  if r.cmd == "where" then
    far_told[low] = now
    reply(who, where_text(), now, { key = "far" })
  elseif r.cmd == "status" then
    local n = queue.count(Q, low)
    if n == 0 then reply(who, "Nothing queued for you.", now, { key = "ask" })
    else reply(who, string.format("%d queued for you, %s.", n, eta_text(queue.ahead(Q, low))), now, { key = "ask" }) end
  elseif r.cmd == "more" then
    send_menu(who, (menu_page[low] or 1) + 1, now)
  elseif r.cmd == "menu" then
    send_menu(who, 1, now)
  else
    ask_buffs(who, p, r, now)
  end
end

-- ---------------------------------------------------------------- casting

local mem = nil           -- the memorize going on: { id, name, gem, at, token }
local mem_failures = 0
local mem_token = 0
local sit_at = -1e9

-- The line that ends a cast: what it means for the job. "retry": try again (up to the retries), "range": the job
-- waits for the target to come closer, "fail": it will not land (the spell does not stack, the target is too low).
local RESULTS = {
  ["Your spell fizzles!"] = "retry",
  ["Your spell is interrupted."] = "retry",
  ["Your casting has been interrupted!"] = "retry",
  ["You can't cast spells while stunned!"] = "retry",
  ["Insufficient Mana to cast this spell!"] = "retry",
  ["Your target is out of range, get closer!"] = "range",
  ["Your target is too far away, get closer!"] = "range",
  ["You cannot see your target."] = "range",
  ["Your spell did not take hold."] = "fail",
  ["Your spell would not have taken hold on your target."] = "fail",
  ["Your spell is too powerful for your intended target."] = "fail",
  ["This spell does not work here."] = "fail",
  ["You must first select a target for this spell!"] = "retry",
}
local FAIL_WORDS = {
  ["Your spell did not take hold."] = "didn't take hold",
  ["Your spell would not have taken hold on your target."] = "would not stack",
  ["Your spell is too powerful for your intended target."] = "too powerful for you",
  ["This spell does not work here."] = "doesn't work here",
}

local function spare_gem()
  local n = tonumber(mq.TLO.Me.NumGems()) or 8
  if S.spare_gem >= 1 and S.spare_gem <= n then return S.spare_gem end
  return n
end

-- Is the job's target where it should be? The spawn id, or nil and why.
local function target_of(job)
  local p = find_player(job.player)
  if not p then return nil, "not in zone" end
  if job.target == "pet" then
    if not p.pet then return nil, "no pet" end
    job.target_id = p.pet
  else
    job.target_id = p.id
  end
  return job.target_id
end

local function check(job)
  local e = spells[job.spell]
  local entry = S.spells[job.spell]
  if not e or not entry or not entry.offer then return "drop", "no longer offered" end
  if not e.gem and not (S.memorize and e.book) then return "drop", "not memorized" end
  local id, why = target_of(job)
  if not id then return "wait", why end
  local sp = mq.TLO.Spawn('id ' .. id)
  local dist = tonumber(sp.Distance()) or 9999
  local ok, _, group_only = catalog.eligible(e)
  if not ok then return "drop", "can't be cast on others" end
  local range = group_only and e.ae_range or e.range
  if range <= 0 then range = 100 end
  if dist > range then
    -- they came, asked and walked off, or their pet did: one tell with where the bot is
    if S.greet_far and not job.far_told then
      job.far_told = true
      tell_far(job.player, { far = true }, mq.gettime())
    end
    return "wait", "out of range"
  end
  if not e.gem then
    if mem and mem.name ~= job.spell then return "wait", "memorizing" end
    return "go"
  end
  if (tonumber(mq.TLO.Me.CurrentMana()) or 0) < e.mana then return "wait", "mana" end
  if mq.TLO.Me.SpellReady(job.spell)() ~= true then return "wait", "gem" end
  return "go"
end

local function finish(job, ok, why, now)
  local e = spells[job.spell]
  queue.finish(Q, job, ok, now, why, e and e.duration_ms)
  local whom = job.target == "pet" and (job.player .. "'s pet") or job.player
  if ok then
    stats.casts = stats.casts + 1
    add_log(string.format("%s on %s", job.spell, whom), "ok")
  else
    stats.failed = stats.failed + 1
    add_log(string.format("%s on %s: %s", job.spell, whom, why or "failed"), "fail")
  end
end

-- What each finished player hears: nothing when it all landed, one line when some did not.
local function report(now)
  for _, r in ipairs(queue.settled(Q)) do
    local bad = {}
    for _, f in ipairs(r.failed) do
      if f.why ~= "no longer offered" or #r.ok == 0 then
        bad[#bad + 1] = menu.label({ name = f.job.spell, alias = (S.spells[f.job.spell] or {}).alias }) ..
          (f.job.target == "pet" and " on your pet" or "") .. " (" .. (f.why or "failed") .. ")"
      end
    end
    if #bad > 0 then
      reply(r.player, "Couldn't cast: " .. table.concat(bad, ", ") .. ".", now, { key = "report" })
    end
  end
end

local function start_memorize(job, now)
  local e = spells[job.spell]
  mem_token = mem_token + 1
  mem = { id = e.id, name = job.spell, gem = spare_gem(), at = now, token = mem_token }
  add_log(string.format("memorizing %s into gem %d", job.spell, mem.gem), "info")
end

local function memorize_step(now)
  if not mem then return end
  if mq.TLO.Me.Gem(mem.name)() then
    hs.close_spell_book()
    add_log("memorized " .. mem.name, "info")
    mem = nil
    mem_failures = 0
    read_spells(now)
    return
  end
  if now - mem.at > MEM_TIMEOUT_MS then
    mem_failures = mem_failures + 1
    add_log("could not memorize " .. mem.name, "fail")
    for _, j in ipairs(queue.list(Q)) do
      if j.spell == mem.name and not (spells[j.spell] or {}).gem then finish(j, false, "not memorized", now) end
    end
    hs.close_spell_book()
    mem = nil
    if mem_failures >= 2 then
      S.memorize = false
      changed()
      say("memorizing did not work twice: turned off (Settings). It needs the Modern UI.")
    end
    return
  end
  -- the spell book works sitting only
  if mq.TLO.Me.Sitting() ~= true and mq.TLO.Me.Casting() == nil and now - sit_at > 2000 then
    sit_at = now
    mq.cmd('/sit')
  end
end

local function start_cast(job, now)
  local e = spells[job.spell]
  current = { job = job, phase = "target", at = now, gem = e.gem, lines = {}, cast_ms = e.cast_ms }
  mq.cmd('/target id ' .. job.target_id)
end

local function cast_step(now)
  local c = current
  if not c then return end
  local job = c.job
  if c.phase == "target" then
    if mq.TLO.Target.ID() == job.target_id or now - c.at > 1000 then
      c.phase, c.at = "start", now
      c.lines = {}
      mq.cmd('/cast ' .. c.gem)
    end
  elseif c.phase == "start" then
    if mq.TLO.Me.Casting() ~= nil then
      c.phase, c.at, c.started = "casting", now, now
    elseif #c.lines > 0 or now - c.at > CAST_START_MS then
      c.phase, c.at = "settle", now
    end
  elseif c.phase == "casting" then
    if mq.TLO.Me.Casting() == nil then c.phase, c.at = "settle", now end
  elseif c.phase == "settle" then
    if now - c.at < SETTLE_MS then return end
    current = nil
    local kind, line = nil, nil
    for _, l in ipairs(c.lines) do
      local k = RESULTS[l]
      if k == "fail" or not kind then kind, line = k, l end
    end
    if not kind and not c.started and (c.cast_ms or 0) > 0 then kind = "retry" end -- it never began
    if not kind then
      finish(job, true, nil, now)
    elseif kind == "fail" then
      finish(job, false, FAIL_WORDS[line] or "failed", now)
    elseif kind == "range" then
      job.waiting = job.waiting or now -- (the queue's hold applies)
    else
      job.tries = job.tries + 1
      local what = (line or "it did not start"):gsub("[%.!]$", ""):lower()
      if job.tries > S.retries then finish(job, false, what, now)
      else add_log(string.format("%s on %s: %s, trying again", job.spell, job.player, what), "warn") end
    end
  end
end

local function idle_step(now)
  if mem then return end
  local job = queue.pick(Q, now, check)
  if job then
    if spells[job.spell].gem then start_cast(job, now)
    elseif S.memorize then start_memorize(job, now) end
    return
  end
  -- nothing to cast now: sit for mana
  if S.sit and mq.TLO.Me.Sitting() ~= true and mq.TLO.Me.Moving() ~= true and mq.TLO.Me.Combat() ~= true and
      mq.TLO.Me.Casting() == nil and (tonumber(mq.TLO.Me.PctMana()) or 100) < 100 and now - sit_at > 5000 then
    sit_at = now
    mq.cmd('/sit')
  end
end

-- ---------------------------------------------------------------- chat lines

mq.event('buffbot_tell', "#1# tells you, '#2#'", on_tell)

mq.event('buffbot_limited', "You have been rate limited, you can send more messages in #1# seconds.", function(_, n)
  local b = limiter.limited(L, mq.gettime(), n)
  add_log(string.format("the server rate limited tells: waiting %ss, %d a minute from now on", n, b), "warn")
end)

-- The server counts what the player sends too: a "You told" that is not the echo of one of the bot's, a shout.
local function outgoing()
  local now = mq.gettime()
  while echoes[1] and now - echoes[1] > 10000 do table.remove(echoes, 1) end
  if echoes[1] then table.remove(echoes, 1) else limiter.external(L, now) end
end
mq.event('buffbot_told', "You told #*#", outgoing)
for _, pat in ipairs({ "You shout, '#*#'", "You auction, '#*#'", "You say out of character, '#*#'" }) do
  mq.event('buffbot_out_' .. pat:sub(5, 9), pat, function() limiter.external(L, mq.gettime()) end)
end

mq.event('buffbot_cast', '#*#', function(line)
  if current and RESULTS[line] then current.lines[#current.lines + 1] = line end
end)

-- ---------------------------------------------------------------- the window's view

local function job_row(j)
  local e = spells[j.spell]
  return {
    id = j.id, player = j.player, target = j.target, spell = j.spell, label = menu.label({ name = j.spell,
      alias = (S.spells[j.spell] or {}).alias }), priority = j.priority, tries = j.tries, why = j.why,
    waiting = j.waiting ~= nil, icon = e and e.icon or -1,
  }
end

hs.ui_function("state", function()
  local now = mq.gettime()
  local rows = {}
  for i, j in ipairs(queue.list(Q)) do
    if i > 60 then break end
    rows[#rows + 1] = job_row(j)
  end
  local cur = nil
  if current then
    cur = job_row(current.job)
    cur.phase = current.phase
    if current.started and (current.cast_ms or 0) > 0 then
      cur.progress = math.min(1, (now - current.started) / current.cast_ms)
    end
  end
  local lim = limiter.status(L, now)
  lim.setting = S.tells
  return {
    open = open, running = running, rev = rev, queue = rows, queued = queue.count(Q), current = cur,
    limiter = lim, me = mq.TLO.Me.CleanName() or "", zone = mq.TLO.Zone.Name() or "",
    mana = tonumber(mq.TLO.Me.PctMana()) or 0, sitting = mq.TLO.Me.Sitting() == true,
    guild = my_guild() ~= nil, stats = { casts = stats.casts, failed = stats.failed, players = stats.nplayers },
    mem = mem and { id = mem.id, name = mem.name, gem = mem.gem, token = mem.token,
      ready = mq.TLO.Me.Sitting() == true and mq.TLO.Me.Casting() == nil } or nil,
    where = where_text(), log_n = #log,
  }
end)

hs.ui_function("settings", function()
  local out = {}
  for k, v in pairs(S) do
    if type(v) ~= "table" then out[k] = v end
  end
  return out
end)

-- The spells, in menu order: what the Spells page lists.
hs.ui_function("spells", function()
  local out = {}
  local n = 0
  for _, name in ipairs(S.order) do
    local e, entry = spells[name], S.spells[name]
    if e and entry then
      local ok, why, group_only, pets = catalog.eligible(e)
      local castable = e.gem ~= nil or (S.memorize and e.book ~= nil)
      local number = nil
      if entry.offer and ok and castable and not group_only then
        n = n + 1
        number = n
      end
      out[#out + 1] = {
        name = name, icon = e.icon, gem = e.gem, book = e.book ~= nil, offer = entry.offer, alias = entry.alias,
        pets = entry.pets, can_pets = pets == true, ok = ok, why = why, group_only = group_only, number = number,
        mana = e.mana, range = e.range, duration = e.duration_ms // 1000, target = e.target_type,
      }
    end
  end
  return out
end)

hs.ui_function("log", function()
  local out = {}
  for i = #log, math.max(1, #log - 120), -1 do out[#out + 1] = log[i] end
  return out
end)

-- The menu as a player sees it now (the Spells page shows it).
hs.ui_function("preview", function()
  return menu.pages(catalog.offers(spells, S.spells, S.order, S.memorize, false), L.max_len,
    { guild_first = S.guild_first and S.who ~= "guild" and my_guild() ~= nil })
end)

hs.ui_function("set", function(k, value) return set(k, value) end)

hs.ui_function("spell", function(name, k, value)
  local e = S.spells[name]
  if not e then return false end
  if k == "offer" or k == "pets" then e[k] = value == true
  elseif k == "alias" then e.alias = tostring(value or ""):gsub("[^%w%-]", ""):sub(1, 12)
  else return false end
  changed()
  return true
end)

hs.ui_function("move", function(name, dir)
  dir = tonumber(dir) or 0
  for i, n in ipairs(S.order) do
    if n == name then
      -- past the spells that are not shown (no longer known) to the next one that is
      local j = i + dir
      while S.order[j] and not spells[S.order[j]] do j = j + dir end
      if S.order[j] then
        S.order[i], S.order[j] = S.order[j], S.order[i]
        changed()
      end
      return true
    end
  end
  return false
end)

local function set_running(on)
  running = on
  if not on then
    queue.cancel(Q)
    L.queue = {}
  end
  rev = rev + 1
  say(on and "running: answering tells." or "paused: tells are not answered, the queue is cleared.")
end

hs.ui_function("command", function(what, arg)
  local now = mq.gettime()
  if what == "close" then open = false
  elseif what == "toggle" then set_running(not running)
  elseif what == "cancel" then
    local j = queue.remove(Q, tonumber(arg) or -1)
    if j then add_log(string.format("removed %s for %s", j.spell, j.player), "info") end
  elseif what == "clear" then queue.cancel(Q)
  elseif what == "clear_log" then log = {}
  elseif what == "refresh" then read_spells(now, true)
  elseif what == "reset_budget" then limiter.configure(L, { budget = S.tells })
  elseif what == "mem_failed" then
    if mem then mem.at = -1e12 end
  end
  return true
end)
hs.menu("Buffbot", "/buffbot show")

-- ---------------------------------------------------------------- the command

mq.bind('/buffbot', function(a)
  a = (a or ""):lower()
  if a == "" or a == "show" then open = not open
  elseif a == "on" or a == "start" then set_running(true)
  elseif a == "off" or a == "pause" or a == "stop" then set_running(false)
  elseif a == "clear" then
    queue.cancel(Q)
    say("queue cleared.")
  elseif a == "menu" then
    for _, p in ipairs(menu.pages(catalog.offers(spells, S.spells, S.order, S.memorize, false), L.max_len)) do say(p) end
  else
    say("/buffbot [show | on | off | clear | menu]")
  end
end)

-- ---------------------------------------------------------------- the loop

say("loaded, paused. Press Start in its window (or /buffbot on) to answer tells.")
local tidy_at = 0
while true do
  local now = mq.gettime()
  load_all()
  me_low = (mq.TLO.Me.CleanName() or ""):lower()
  if now - gems_at > GEMS_MS then read_spells(now) end
  mq.doevents()
  now = mq.gettime()
  if running then
    if current then cast_step(now)
    elseif mem then memorize_step(now)
    end
    if not current and not mem then idle_step(now) end
    report(now)
  elseif current then
    cast_step(now) -- a cast going on when paused finishes
  end
  local to, text = limiter.next(L, now)
  if to then
    echoes[#echoes + 1] = now
    -- /noparse: what players write is never read as ${...}
    mq.cmd('/noparse /tell ' .. to .. ' ' .. text)
  end
  if now - tidy_at > 60000 then
    tidy_at = now
    queue.tidy(Q, now)
  end
  save_due(now)
  mq.delay(TICK_MS)
end
