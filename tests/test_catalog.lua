local catalog = require('lib.catalog')

local function sp(t) t.beneficial = t.beneficial ~= false return t end

case("what can be offered", function()
  check(catalog.eligible(sp({ target_type = "Single" })), "single")
  local ok, why = catalog.eligible(sp({ target_type = "Self" }))
  check(not ok and why == "self only", "self")
  ok = catalog.eligible(sp({ target_type = "Pet" }))
  check(not ok, "the caster's pet")
  ok = catalog.eligible(sp({ target_type = "Single", beneficial = false }))
  check(not ok, "harmful")
  local g_ok, _, group_only, pets = catalog.eligible(sp({ target_type = "Group v2" }))
  check(g_ok and group_only and not pets, "group: members only, not pets")
  local _, _, _, single_pets = catalog.eligible(sp({ target_type = "Single" }))
  check(single_pets, "a single target spell can go on a pet")
end)

case("the first time a spell is seen", function()
  check(catalog.default_entry(sp({ target_type = "Single", gem = 1, duration_ms = 60000 })).offer, "memorized buff")
  check(not catalog.default_entry(sp({ target_type = "Single", book = 3, duration_ms = 60000 })).offer, "book only")
  check(not catalog.default_entry(sp({ target_type = "Single", gem = 1, duration_ms = 0 })).offer, "a heal")
  check(not catalog.default_entry(sp({ target_type = "Self", gem = 1, duration_ms = 60000 })).offer, "self")
end)

case("the menu: offered, castable, numbered in order", function()
  local spells = {
    A = sp({ target_type = "Single", gem = 1 }),
    B = sp({ target_type = "Single", book = 4 }),
    G = sp({ target_type = "Group v1", gem = 2 }),
    S = sp({ target_type = "Self", gem = 3 }),
    N = sp({ target_type = "Single", gem = 4 }),
  }
  local entries = { A = { offer = true, pets = true }, B = { offer = true }, G = { offer = true },
    S = { offer = true }, N = { offer = false } }
  local order = { "B", "G", "A", "S", "N" }
  local o = catalog.offers(spells, entries, order, false, false)
  eq(#o, 1, "only A without memorizing or a group")
  eq(o[1].name .. o[1].n, "A1", "numbered")
  check(o[1].pets, "pets")
  o = catalog.offers(spells, entries, order, true, true)
  eq(#o, 3, "B (book), G (group), A")
  eq(o[1].name .. o[2].name .. o[3].name, "BGA", "the owner's order")
end)

case("the order keeps its spells and adds new ones memorized first", function()
  local spells = { Z = { gem = 1 }, Y = { book = 1 }, X = { gem = 2 }, Old = nil }
  local order = catalog.merge_order({ "Old", "X" }, spells)
  eq(table.concat(order, " "), "Old X Z Y", "kept, then new by gem")
end)
