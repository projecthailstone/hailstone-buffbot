local menu = require('lib.menu')

local function offers(n, pets)
  local out = {}
  for i = 1, n do
    out[i] = { n = i, name = "Spell Number " .. i .. " Rk. II", alias = "", pets = pets }
  end
  return out
end

case("one page when it fits", function()
  local pages = menu.pages({ { n = 1, name = "Virtue", alias = "" }, { n = 2, name = "Temperance", alias = "temp",
    pets = true } }, 220)
  eq(#pages, 1, "one tell")
  eq(pages[1], "Buffs: 1 Virtue, 2 temp. Pet: 2. Tell me: buff 1 2, pet 2, buff all.", "the text")
  eq(menu.pages({ { n = 1, name = "Virtue", alias = "" } }, 220)[1], "Buffs: 1 Virtue. Tell me: buff 1.", "one spell")
end)

case("pages never pass the length, and the rank is left off", function()
  local pages = menu.pages(offers(30, true), 220)
  check(#pages > 1, "several pages")
  for i, p in ipairs(pages) do check(#p <= 220, "page " .. i .. " is " .. #p) end
  check(pages[1]:find("(more)", 1, true) ~= nil, "the first says more")
  check(pages[#pages]:find("(more)", 1, true) == nil, "the last does not")
  check(pages[1]:find("Rk.", 1, true) == nil, "no rank")
  check(pages[1]:find("Pet: all", 1, true) ~= nil, "all for pets")
  -- every spell is on a page
  local all = table.concat(pages, " ")
  for i = 1, 30 do check(all:find(" " .. i .. " Spell Number " .. i .. "[,.]") ~= nil, "spell " .. i) end
end)

case("nothing to offer", function()
  eq(menu.pages({}, 220)[1], "Sorry, I have no buffs to offer right now.", "said so")
end)
