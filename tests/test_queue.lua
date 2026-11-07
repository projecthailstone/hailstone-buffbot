local queue = require('lib.queue')

local function go() return "go" end
local function items(...)
  local out = {}
  for _, n in ipairs({ ... }) do out[#out + 1] = { spell = n, target = "self", target_id = 1 } end
  return out
end

case("one player's spells in the order asked", function()
  local Q = queue.new({})
  queue.add(Q, "Ann", 0, items("A", "B", "C"), 0)
  local j = queue.pick(Q, 0, go)
  eq(j.spell, "A", "first")
  queue.finish(Q, j, true, 1, nil, 0)
  eq(queue.pick(Q, 1, go).spell, "B", "second")
end)

case("players take turns", function()
  local Q = queue.new({})
  queue.add(Q, "Ann", 0, items("A1", "A2", "A3"), 0)
  queue.add(Q, "Bob", 0, items("B1", "B2"), 1)
  local order = {}
  for t = 1, 5 do
    local j = queue.pick(Q, t, go)
    order[#order + 1] = j.spell
    queue.finish(Q, j, true, t, nil, 0)
  end
  eq(table.concat(order, " "), "A1 B1 A2 B2 A3", "round robin")
end)

case("guild members go first", function()
  local Q = queue.new({})
  queue.add(Q, "Ann", 0, items("A1", "A2"), 0)
  queue.add(Q, "Gil", 1, items("G1", "G2"), 5)
  local order = {}
  for t = 10, 13 do
    local j = queue.pick(Q, t, go)
    order[#order + 1] = j.spell
    queue.finish(Q, j, true, t, nil, 0)
  end
  eq(table.concat(order, " "), "G1 G2 A1 A2", "priority first")
  eq(queue.ahead(Q, "ann"), 0, "empty now")
end)

case("a job that cannot go yet does not block the others, and is dropped after the hold", function()
  local Q = queue.new({ hold_ms = 1000 })
  queue.add(Q, "Far", 0, items("F"), 0)
  queue.add(Q, "Near", 0, items("N"), 0)
  local function check(j) if j.low == "far" then return "wait", "out of range" end return "go" end
  local j = queue.pick(Q, 0, check)
  eq(j.spell, "N", "the near one")
  queue.finish(Q, j, true, 0, nil, 0)
  eq(queue.pick(Q, 500, check), nil, "only the far one waits")
  eq(Q.jobs[1].why, "out of range", "why it waits")
  eq(queue.pick(Q, 1600, check), nil, "dropped")
  eq(queue.count(Q), 0, "gone")
  local reports = queue.settled(Q)
  eq(#reports, 2, "two players done")
  eq(reports[1].player, "Far", "sorted")
  eq(reports[1].failed[1].why, "out of range", "the reason")
  eq(#reports[2].failed, 0, "Near is fine")
end)

case("the same spell twice is queued once; the queue has limits", function()
  local Q = queue.new({ max_queue = 3, max_per_player = 2 })
  local added, skipped = queue.add(Q, "Ann", 0, items("A", "A", "B", "C"), 0)
  eq(#added, 2, "A and B")
  eq(skipped[1].why, "queued", "A again")
  eq(skipped[2].why, "full", "C past the player's limit")
  queue.add(Q, "Bob", 0, items("X", "Y"), 0)
  eq(queue.count(Q), 3, "the whole queue's limit")
end)

case("the request wait", function()
  local Q = queue.new({ cooldown_ms = 60000 })
  eq(queue.cooldown(Q, "ann", 0), 0, "first time")
  queue.touch(Q, "ann", 1000)
  eq(queue.cooldown(Q, "ann", 31000), 30000, "half way")
  eq(queue.cooldown(Q, "ann", 61000), 0, "over")
end)

case("rebuff memory: half the duration", function()
  local Q = queue.new({})
  queue.add(Q, "Ann", 0, items("Virtue"), 0)
  local j = queue.pick(Q, 0, go)
  queue.finish(Q, j, true, 1000, nil, 3600000)
  check(queue.fresh(Q, "ann", "self", "virtue", 1000 + 1700000) > 0, "still fresh")
  eq(queue.fresh(Q, "ann", "self", "Virtue", 1000 + 1800001), 0, "past half")
  eq(queue.fresh(Q, "ann", "pet", "Virtue", 2000), 0, "the pet is another target")
  queue.tidy(Q, 1000 + 1800001)
  eq(next(Q.memory), nil, "tidied")
end)

case("cancel and remove", function()
  local Q = queue.new({})
  queue.add(Q, "Ann", 0, items("A", "B"), 0)
  local added = queue.add(Q, "Bob", 0, items("C"), 0)
  eq(queue.cancel(Q, "ann"), 2, "Ann's two")
  eq(queue.remove(Q, added[1].id).spell, "C", "by id")
  eq(queue.count(Q), 0, "empty")
  eq(#queue.settled(Q), 0, "a cancel leaves nothing to report")
end)

case("a report waits until the player's last job is done", function()
  local Q = queue.new({})
  queue.add(Q, "Ann", 0, items("A", "B"), 0)
  local j = queue.pick(Q, 0, go)
  queue.finish(Q, j, false, 0, "didn't take hold", 0)
  eq(#queue.settled(Q), 0, "B still waits")
  j = queue.pick(Q, 1, go)
  queue.finish(Q, j, true, 1, nil, 0)
  local r = queue.settled(Q)
  eq(#r, 1, "now")
  eq(#r[1].ok, 1, "one landed")
  eq(r[1].failed[1].why, "didn't take hold", "one did not")
end)
