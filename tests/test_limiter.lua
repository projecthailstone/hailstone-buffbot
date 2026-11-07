local limiter = require('lib.limiter')

case("four tells a minute, then it waits for the oldest to leave the window", function()
  local L = limiter.new({ budget = 4, gap_ms = 0 })
  for i = 1, 6 do limiter.push(L, "P" .. i, "hello " .. i, 0) end
  local sent = 0
  for t = 0, 59000, 1000 do
    while limiter.next(L, t) do sent = sent + 1 end
  end
  eq(sent, 4, "sent in the first minute")
  eq(limiter.wait(L, 59000), 1000, "wait until the first send is a minute old")
  check(limiter.next(L, 60000) ~= nil, "the fifth goes at 60 s")
end)

case("any 60 s holds at most the budget (a sliding window keeps every fixed one under it)", function()
  local L = limiter.new({ budget = 4, gap_ms = 1500, max_age_ms = 1e9 })
  for i = 1, 40 do limiter.push(L, "P" .. i, "x", 0) end
  local times = {}
  for t = 0, 600000, 100 do
    if limiter.next(L, t) then times[#times + 1] = t end
  end
  for i = 1, #times do
    local n = 0
    for j = i, #times do if times[j] - times[i] < 60000 then n = n + 1 end end
    check(n <= 4, "window from " .. times[i] .. " holds " .. n)
  end
  check(#times >= 36, "it keeps sending: " .. #times)
end)

case("a gap between two tells", function()
  local L = limiter.new({ budget = 10, gap_ms = 1500 })
  limiter.push(L, "A", "one", 0)
  limiter.push(L, "B", "two", 0)
  check(limiter.next(L, 0), "first")
  eq(limiter.next(L, 1000), nil, "too soon")
  eq(limiter.next(L, 1500), "B", "after the gap")
end)

case("two messages for one player become one tell", function()
  local L = limiter.new({})
  limiter.push(L, "Ann", "Queued 2.", 0)
  limiter.push(L, "ann", "Still on you: SoW.", 0)
  eq(#L.queue, 1, "one tell")
  local _, text = limiter.next(L, 0)
  eq(text, "Queued 2.  Still on you: SoW.", "joined")
end)

case("a keyed message replaces the older one of its key", function()
  local L = limiter.new({})
  limiter.push(L, "Ann", "menu one", 0, { key = "menu" })
  limiter.push(L, "Ann", "menu two", 10, { key = "menu" })
  eq(#L.queue, 1, "one left")
  eq(L.queue[1].text, "menu two", "the newer")
end)

case("old messages are dropped, not sent late", function()
  local L = limiter.new({ budget = 1, gap_ms = 0, max_age_ms = 120000 })
  limiter.push(L, "A", "a", 0)
  limiter.push(L, "B", "b", 0)
  limiter.push(L, "C", "c", 70000)
  check(limiter.next(L, 0), "A goes")
  eq(limiter.next(L, 60000), "B", "B after the window")
  eq(limiter.next(L, 125000), "C", "C is still young enough")
  limiter.push(L, "D", "d", 130000)
  eq(limiter.next(L, 300000), nil, "D waited too long")
  eq(L.dropped, 1, "counted")
end)

case("the server's rate limited line blocks and lowers the budget", function()
  local L = limiter.new({ budget = 4, gap_ms = 0 })
  limiter.push(L, "A", "a", 0)
  eq(limiter.limited(L, 0, "30"), 3, "budget down by one")
  eq(limiter.next(L, 20000), nil, "blocked")
  check(limiter.next(L, 31000) ~= nil, "after the seconds the server gave")
  for _ = 1, 10 do limiter.limited(L, 0, 1) end
  eq(L.budget, 1, "never below one")
end)

case("the player's own tells count", function()
  local L = limiter.new({ budget = 4, gap_ms = 0 })
  for _ = 1, 4 do limiter.external(L, 0) end
  limiter.push(L, "A", "a", 0)
  eq(limiter.next(L, 1000), nil, "the budget is used")
end)

case("the budget is never past the server's maximum", function()
  local L = limiter.new({ budget = 50 })
  eq(L.budget, limiter.HARD_MAX, "held to 12")
end)

case("long text is split between words", function()
  local parts = limiter.split(string.rep("word ", 100), 50)
  for _, p in ipairs(parts) do check(#p <= 50, "piece of " .. #p) end
  local joined = table.concat(parts, " "):gsub("%s+", " "):gsub("%s+$", "")
  eq(joined, (string.rep("word ", 100):gsub("%s+$", "")), "nothing lost")
end)
