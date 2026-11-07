-- The tells Buffbot sends, held to the server's chat limit.
--
-- Stock EQEmu (zone/client.cpp, Client::ChannelMessageReceived, rule Chat:EnableAntiSpam) counts every tell, shout,
-- auction and OOC message in a window of Chat:IntervalDurationMS (60 s). Chat:MinimumMessagesPerInterval (4) plus
-- the player's karma, up to Chat:MaximumMessagesPerInterval (12), go through; each one past that is refused with
-- "You have been rate limited, you can send more messages in N seconds." and still counts, and past
-- Chat:MaxMessagesBeforeKick (20) in one window the player is disconnected.
--
-- The server's window is fixed and starts on its own timer, which a client cannot see. A sliding window of the same
-- length that never holds more than the budget keeps every fixed window under it too, so that is what is kept
-- here: the send times of the last minute. What the player types (or another script sends) counts against the same
-- budget on the server, so `external` adds those as they are seen.
--
-- Messages wait in a queue, oldest first. Two for the same player are joined into one tell when they fit, and one
-- that waited too long is dropped (an answer two minutes late helps nobody and costs a tell).
local M = {}

M.HARD_MAX = 12            -- the server's Chat:MaximumMessagesPerInterval: never more, whatever the settings say

local DEFAULTS = { budget = 4, window_ms = 60000, gap_ms = 1500, max_age_ms = 120000, max_len = 220 }

function M.new(opts)
  local L = { sent = {}, queue = {}, blocked_until = 0, last = -1e12, seq = 0, dropped = 0, total = 0 }
  for k, v in pairs(DEFAULTS) do L[k] = v end
  M.configure(L, opts or {})
  return L
end

function M.configure(L, opts)
  for k in pairs(DEFAULTS) do
    if opts[k] ~= nil then L[k] = opts[k] end
  end
  L.budget = math.max(1, math.min(M.HARD_MAX, math.floor(L.budget)))
end

local function prune(L, now)
  local keep = {}
  for _, t in ipairs(L.sent) do
    if now - t < L.window_ms then keep[#keep + 1] = t end
  end
  L.sent = keep
end

-- Messages sent in the last window (the bot's own and the counted external ones).
function M.used(L, now)
  prune(L, now)
  return #L.sent
end

-- Milliseconds until a message may go (0: now).
function M.wait(L, now)
  prune(L, now)
  local w = 0
  if L.blocked_until > now then w = L.blocked_until - now end
  if now - L.last < L.gap_ms then w = math.max(w, L.gap_ms - (now - L.last)) end
  if #L.sent >= L.budget then
    -- the oldest of the last `budget` sends has to leave the window
    local oldest = L.sent[#L.sent - L.budget + 1]
    w = math.max(w, oldest + L.window_ms - now)
  end
  return w
end

-- Splits text into pieces of at most max_len characters, between words where it can.
function M.split(text, max_len)
  local out = {}
  while #text > max_len do
    local cut = max_len
    local space = text:sub(1, max_len + 1):match(".*() ")
    if space and space > max_len * 0.5 then cut = space - 1 end
    out[#out + 1] = text:sub(1, cut)
    text = text:sub(cut + 1):gsub("^ +", "")
  end
  if text ~= "" then out[#out + 1] = text end
  return out
end

-- Queues a tell. opts.key: a message that replaces a queued one with the same key for that player (a newer menu, a
-- newer "you are too far away"). Returns how many messages are waiting.
function M.push(L, to, text, now, opts)
  opts = opts or {}
  local low = to:lower()
  if opts.key then
    for i = #L.queue, 1, -1 do
      local q = L.queue[i]
      if q.low == low and q.key == opts.key then table.remove(L.queue, i) end
    end
  end
  for _, piece in ipairs(M.split(text, L.max_len)) do
    local joined = false
    for _, q in ipairs(L.queue) do
      if q.low == low and not opts.key and not q.key and #q.text + 2 + #piece <= L.max_len then
        if q.text ~= piece then q.text = q.text .. "  " .. piece end
        joined = true
        break
      end
    end
    if not joined then
      L.seq = L.seq + 1
      L.queue[#L.queue + 1] = { to = to, low = low, text = piece, at = now, key = opts.key, id = L.seq }
    end
  end
  return #L.queue
end

-- Forgets what is queued for a player (they asked to cancel, or they were answered in another way).
function M.drop_for(L, to)
  local low = to:lower()
  for i = #L.queue, 1, -1 do
    if L.queue[i].low == low then table.remove(L.queue, i) end
  end
end

-- The next tell to send now, or nil. It is counted as sent.
function M.next(L, now)
  while L.queue[1] and now - L.queue[1].at > L.max_age_ms do
    table.remove(L.queue, 1)
    L.dropped = L.dropped + 1
  end
  if not L.queue[1] or M.wait(L, now) > 0 then return nil end
  local q = table.remove(L.queue, 1)
  L.sent[#L.sent + 1] = now
  L.last = now
  L.total = L.total + 1
  return q.to, q.text
end

-- A message someone else sent that the server counts (the player's own tell, shout, auction or OOC).
function M.external(L, now)
  L.sent[#L.sent + 1] = now
end

-- The server said "You have been rate limited, you can send more messages in N seconds": nothing goes until then,
-- the window counts as full, and the budget comes down by one (the karma part of the server's number is not known;
-- this is the only sign of it). Returns the new budget.
function M.limited(L, now, seconds)
  seconds = tonumber(seconds) or 60
  L.blocked_until = math.max(L.blocked_until, now + seconds * 1000 + 1000)
  L.budget = math.max(1, L.budget - 1)
  L.limited_at = now
  return L.budget
end

function M.status(L, now)
  local used = M.used(L, now)
  local reset = 0
  if used > 0 then reset = math.max(0, L.sent[1] + L.window_ms - now) end
  return {
    used = used, budget = L.budget, wait = M.wait(L, now), reset = reset, queued = #L.queue,
    blocked = L.blocked_until > now and (L.blocked_until - now) or 0, total = L.total, dropped = L.dropped,
  }
end

return M
