local request = require('lib.request')

local OFFERS = {
  { n = 1, name = "Virtue", alias = "" },
  { n = 2, name = "Temperance", alias = "temp" },
  { n = 3, name = "Spirit of Wolf", alias = "sow" },
  { n = 4, name = "Clarity II", alias = "" },
  { n = 5, name = "Clarity", alias = "" },
}

local function names(list)
  local out = {}
  for _, o in ipairs(list) do out[#out + 1] = o.name end
  return table.concat(out, ",")
end

case("the menu words", function()
  for _, t in ipairs({ "buffs", "list", "help", "?", "menu", "", "hello there", "Buffs?" }) do
    eq(request.parse(t).cmd, t == "hello there" and "buff" or "menu", t)
  end
  check(request.parse("hello there").maybe, "words that may name nothing")
  eq(request.parse("buff").cmd, "menu", "buff alone")
  eq(request.parse("more").cmd, "more", "more")
end)

case("buff numbers, ranges and all", function()
  local r = request.parse("buff 1 3")
  eq(r.cmd, "buff", "cmd")
  eq(names((request.resolve(r.picks, r.all, OFFERS))), "Virtue,Spirit of Wolf", "1 3")
  r = request.parse("buff 1-3, 5")
  eq(names((request.resolve(r.picks, r.all, OFFERS))), "Virtue,Temperance,Spirit of Wolf,Clarity", "range")
  r = request.parse("Buff all please")
  check(r.all, "all")
  eq(#(request.resolve(r.picks, r.all, OFFERS)), 5, "all of them")
  r = request.parse("1 2")
  eq(r.cmd, "buff", "numbers alone")
  check(not r.maybe, "numbers are a request")
end)

case("pets", function()
  local r = request.parse("pet 1 2")
  eq(r.cmd, "pet", "pet")
  eq(#r.picks, 2, "picks")
  r = request.parse("buff pet all")
  eq(r.cmd, "pet", "buff pet")
  check(r.all, "all")
  eq(request.parse("pet").cmd, "menu", "pet alone is the menu")
end)

case("names, aliases and the start of a name", function()
  local r = request.parse("buff sow temp")
  eq(names((request.resolve(r.picks, r.all, OFFERS))), "Temperance,Spirit of Wolf", "aliases")
  r = request.parse("virtue")
  eq(names((request.resolve(r.picks, r.all, OFFERS))), "Virtue", "a name alone")
  r = request.parse("buff spirit of wolf")
  eq(names((request.resolve(r.picks, r.all, OFFERS))), "Spirit of Wolf", "a name of words")
  r = request.parse("buff wolf")
  eq(names((request.resolve(r.picks, r.all, OFFERS))), "Spirit of Wolf", "a word of the name")
  r = request.parse("buff clar")
  local chosen, unknown = request.resolve(r.picks, r.all, OFFERS)
  eq(#chosen, 0, "two spells start so: neither")
  eq(unknown[1], "clar", "named as unknown")
  r = request.parse("pet sow")
  local soft = { { n = 1, name = "Spirit of Wolf", alias = "" }, { n = 2, name = "Shield of Words Rk. II", alias = "" },
    { n = 3, name = "Spirit of Bear", alias = "" } }
  eq(names((request.resolve(r.picks, r.all, soft))), "", "two spells have those initials: neither")
  table.remove(soft, 2)
  eq(names((request.resolve(r.picks, r.all, soft))), "Spirit of Wolf", "initials")
  r = request.parse("buff sob")
  eq(names((request.resolve(r.picks, r.all, soft))), "Spirit of Bear", "initials, another")
  r = request.parse("buff clarity")
  eq(names((request.resolve(r.picks, r.all, OFFERS))), "Clarity", "a whole name wins over a start")
end)

case("force, cancel, where, status", function()
  check(request.parse("buff 1 force").force, "force")
  eq(request.parse("cancel").cmd, "cancel", "cancel")
  eq(request.parse("STOP").cmd, "cancel", "stop")
  eq(request.parse("where").cmd, "where", "where")
  eq(request.parse("queue").cmd, "status", "queue")
end)

case("numbers that name nothing are unknown, filler is not", function()
  local r = request.parse("buff 1 9 of")
  local chosen, unknown = request.resolve(r.picks, r.all, OFFERS)
  eq(#chosen, 1, "one")
  eq(table.concat(unknown, " "), "9", "9 is unknown, 'of' is filler")
end)

case("a link in a tell is ignored", function()
  local r = request.parse("buff \x1200ABCDEF Some Item\x12 1")
  eq(r.picks[#r.picks], "1", "the number after the link")
end)
