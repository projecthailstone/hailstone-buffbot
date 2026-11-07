-- The casts players asked for, in the order Buffbot works through them, and what it cast on whom.
--
-- Order: guild members first when the owner wants that (priority 1, everyone else 0); within a priority the
-- player served longest ago goes next, so one "buff all" does not hold up everyone behind it; a player's own
-- spells go in the order they asked. A cast that cannot go yet (out of range, no mana, the gem not ready) waits
-- without blocking the others.
--
-- Rebuff memory: the target's buffs cannot be read on a stock server (they come only to GMs, the Inspect Buffs AA
-- or a server rule), so what the bot cast itself is remembered, and a spell asked for again within the first half
-- of its duration is skipped unless the player says "force".
local M = {}

local DEFAULTS = { cooldown_ms = 60000, max_queue = 40, max_per_player = 12, hold_ms = 120000 }

function M.new(opts)
  local Q = { jobs = {}, seq = 0, asked = {}, served = {}, memory = {}, report = {} }
  for k, v in pairs(DEFAULTS) do Q[k] = v end
  M.configure(Q, opts or {})
  return Q
end

function M.configure(Q, opts)
  for k in pairs(DEFAULTS) do
    if opts[k] ~= nil then Q[k] = opts[k] end
  end
end

local function key(low, target, spell) return low .. "|" .. target .. "|" .. spell:lower() end

-- Milliseconds until this player may ask again (0: now).
function M.cooldown(Q, low, now)
  local t = Q.asked[low]
  if not t then return 0 end
  return math.max(0, t + Q.cooldown_ms - now)
end

function M.touch(Q, low, now) Q.asked[low] = now end

function M.count(Q, low)
  local n = 0
  for _, j in ipairs(Q.jobs) do if not low or j.low == low then n = n + 1 end end
  return n
end

function M.has(Q, low, target, spell)
  local k = key(low, target, spell)
  for _, j in ipairs(Q.jobs) do if j.key == k then return j end end
  return nil
end

-- Time left on what the bot cast: the ms until the spell is past half its duration, or 0.
function M.fresh(Q, low, target, spell, now)
  local m = Q.memory[key(low, target, spell)]
  if not m or m.half <= now then return 0 end
  return m.half - now
end

function M.remember(Q, low, target, spell, now, duration_ms)
  if not duration_ms or duration_ms <= 0 then return end
  Q.memory[key(low, target, spell)] = { at = now, half = now + duration_ms / 2 }
end

-- Drops what is long past (a memory whose half went by) so the table does not grow all session.
function M.tidy(Q, now)
  for k, m in pairs(Q.memory) do if m.half <= now then Q.memory[k] = nil end end
  for low, t in pairs(Q.asked) do if now - t > Q.cooldown_ms * 4 then Q.asked[low] = nil end end
end

-- Queues spells for a player. items: { { spell = name, target = "self" | "pet", target_id = id } }. Returns the
-- jobs added and the items left out with why ("queued": already waiting, "full").
function M.add(Q, player, priority, items, now)
  local low = player:lower()
  local added, skipped = {}, {}
  for _, it in ipairs(items) do
    local k = key(low, it.target, it.spell)
    if M.has(Q, low, it.target, it.spell) then
      skipped[#skipped + 1] = { item = it, why = "queued" }
    elseif #Q.jobs >= Q.max_queue or M.count(Q, low) >= Q.max_per_player then
      skipped[#skipped + 1] = { item = it, why = "full" }
    else
      Q.seq = Q.seq + 1
      local j = {
        id = Q.seq, player = player, low = low, target = it.target, target_id = it.target_id, spell = it.spell,
        key = k, priority = priority or 0, at = now, tries = 0, why = nil,
      }
      Q.jobs[#Q.jobs + 1] = j
      added[#added + 1] = j
    end
  end
  return added, skipped
end

-- The order players are served in now: { low, ... }.
function M.order(Q)
  local seen, players = {}, {}
  for _, j in ipairs(Q.jobs) do
    if not seen[j.low] then
      seen[j.low] = { low = j.low, priority = j.priority, first = j.id, served = Q.served[j.low] or -1e15 }
      players[#players + 1] = seen[j.low]
    elseif j.priority > seen[j.low].priority then
      seen[j.low].priority = j.priority
    end
  end
  table.sort(players, function(a, b)
    if a.priority ~= b.priority then return a.priority > b.priority end
    if a.served ~= b.served then return a.served < b.served end
    return a.first < b.first
  end)
  local out = {}
  for i, p in ipairs(players) do out[i] = p.low end
  return out
end

-- The jobs in the order they would go (for the window).
function M.list(Q)
  local out = {}
  for _, low in ipairs(M.order(Q)) do
    for _, j in ipairs(Q.jobs) do if j.low == low then out[#out + 1] = j end end
  end
  return out
end

-- How many casts are ahead of this player's first one.
function M.ahead(Q, low)
  local n = 0
  for _, l in ipairs(M.order(Q)) do
    if l == low then return n end
    n = n + M.count(Q, l)
  end
  return n
end

local function take(Q, job)
  for i, j in ipairs(Q.jobs) do
    if j == job then
      table.remove(Q.jobs, i)
      return true
    end
  end
  return false
end

local function note(Q, job, ok, why)
  local r = Q.report[job.low]
  if not r then
    r = { player = job.player, ok = {}, failed = {} }
    Q.report[job.low] = r
  end
  if ok then r.ok[#r.ok + 1] = job
  else r.failed[#r.failed + 1] = { job = job, why = why } end
end

-- The next job to cast. check(job) returns "go", "wait" or "drop" (with a reason): a dropped job is taken off and
-- goes into its player's report. A job waiting for longer than hold_ms (out of range all that time) is dropped.
function M.pick(Q, now, check)
  for _, low in ipairs(M.order(Q)) do
    local i = 1
    while i <= #Q.jobs do
      local j = Q.jobs[i]
      if j.low == low then
        local what, why = check(j)
        if what == "go" then
          j.waiting = nil
          return j
        elseif what == "drop" then
          table.remove(Q.jobs, i)
          note(Q, j, false, why)
          i = i - 1
        else
          j.waiting = j.waiting or now
          j.why = why
          if now - j.waiting > Q.hold_ms then
            table.remove(Q.jobs, i)
            note(Q, j, false, why or "waited too long")
            i = i - 1
          end
        end
      end
      i = i + 1
    end
  end
  return nil
end

-- A job is over: landed (ok) or failed for good.
function M.finish(Q, job, ok, now, why, duration_ms)
  take(Q, job)
  Q.served[job.low] = now
  if ok then M.remember(Q, job.low, job.target, job.spell, now, duration_ms) end
  note(Q, job, ok, why)
end

-- Takes the jobs of a player off (or every player's). Returns how many.
function M.cancel(Q, low)
  local n = 0
  for i = #Q.jobs, 1, -1 do
    if not low or Q.jobs[i].low == low then
      table.remove(Q.jobs, i)
      n = n + 1
    end
  end
  if low then Q.report[low] = nil else Q.report = {} end
  return n
end

function M.remove(Q, id)
  for i, j in ipairs(Q.jobs) do
    if j.id == id then
      table.remove(Q.jobs, i)
      return j
    end
  end
  return nil
end

-- The reports of the players whose jobs are all done: { { player, ok = { job }, failed = { { job, why } } } }.
function M.settled(Q)
  local out = {}
  for low, r in pairs(Q.report) do
    if M.count(Q, low) == 0 then
      out[#out + 1] = r
      Q.report[low] = nil
    end
  end
  table.sort(out, function(a, b) return a.player < b.player end)
  return out
end

return M
