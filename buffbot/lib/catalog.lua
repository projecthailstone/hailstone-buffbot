-- Which of the bot's spells can be offered, and the menu they make.
--
-- A spell can be offered when it is beneficial and lands on someone the bot targets: "Single" (also on another
-- player's pet), or a group spell ("Group v1", "Group v2", "Single in Group"), which only reaches the bot's own
-- group, so it is offered only to members of it. Self-only spells and the caster's own pet spells ("Pet", "Pet2")
-- can never reach a requester and are left out.
local M = {}

local SINGLE = { ["Single"] = true }
local GROUP = { ["Group v1"] = true, ["Group v2"] = true, ["Single in Group"] = true }

-- ok, why (when not), group_only, pets
function M.eligible(info)
  if not info then return false, "unknown spell" end
  if not info.beneficial then return false, "harmful" end
  local t = info.target_type or ""
  if SINGLE[t] then return true, nil, false, true end
  if GROUP[t] then return true, nil, true, false end
  if t == "Self" then return false, "self only" end
  if t == "Pet" or t == "Pet2" then return false, "your own pet only" end
  return false, "target: " .. t
end

-- The default for a spell seen for the first time: memorized buffs (a duration) are offered, book spells, heals and
-- the rest wait for the owner to tick them.
function M.default_entry(info)
  local ok, _, _, pets = M.eligible(info)
  return { offer = ok and info.gem ~= nil and (info.duration_ms or 0) > 0, alias = "", pets = pets == true }
end

-- The menu: the offered spells the bot can cast (memorized, or in the book when memorizing is on), numbered in the
-- owner's order. spells: { [name] = info } (the catalog), entries: settings per name, order: names in order.
-- in_group: the requester is in the bot's group (nil: the generic menu, group spells left out).
function M.offers(spells, entries, order, memorize, in_group)
  local out = {}
  for _, name in ipairs(order) do
    local e, info = entries[name], spells[name]
    if e and e.offer and info then
      local ok, _, group_only, pets = M.eligible(info)
      local castable = info.gem ~= nil or (memorize and info.book ~= nil)
      if ok and castable and (not group_only or in_group) then
        out[#out + 1] = { n = #out + 1, name = name, alias = e.alias, pets = pets and e.pets, info = info,
          group_only = group_only }
      end
    end
  end
  return out
end

-- The order with every catalog spell in it once: the kept order first (spells no longer known stay, so a spell
-- forgotten for a while keeps its number), then new ones, memorized first, by name.
function M.merge_order(order, spells)
  local seen, out = {}, {}
  for _, n in ipairs(order or {}) do
    if not seen[n] then out[#out + 1] = n seen[n] = true end
  end
  local new = {}
  for n in pairs(spells) do if not seen[n] then new[#new + 1] = n end end
  table.sort(new, function(a, b)
    local ga, gb = spells[a].gem or 99, spells[b].gem or 99
    if ga ~= gb then return ga < gb end
    return a < b
  end)
  for _, n in ipairs(new) do out[#out + 1] = n end
  return out
end

return M
