-- What a player's tell asks for, and which of the offered spells the words name.
--
--   buffs | list | menu | help | ?      the menu (anything not understood gets it too)
--   more                                the menu's next page
--   buff 1 3 | buff 1-3 | buff all      spells on the player (numbers from the menu, aliases or names)
--   pet 2 | pet all                     spells on the player's pet
--   ... force                           cast even what the bot cast on them a short while ago
--   cancel | stop                       forget what is queued for them
--   where | loc                         where the bot is
--   queue | status                      how long until their turn
local M = {}

local CMDS = {
  buffs = "menu", buff = "buff", b = "buff", list = "menu", menu = "menu", help = "menu", ["?"] = "menu",
  spells = "menu", more = "more", next = "more", pet = "pet", pets = "pet", cancel = "cancel", stop = "cancel",
  where = "where", loc = "where", location = "where", queue = "status", status = "status",
}

local function clean(text)
  text = tostring(text or "")
  text = text:gsub("\x12[^\x12]*\x12", " ") -- an item or spell link
  text = text:gsub("[%c]", " ")
  return text
end

-- { cmd = "menu" | "more" | "buff" | "pet" | "cancel" | "where" | "status", picks = { words }, all, force }
function M.parse(text)
  local words = {}
  for w in clean(text):lower():gmatch("[^%s,;]+") do words[#words + 1] = w end
  local r = { cmd = "menu", picks = {}, all = false, force = false }
  if #words == 0 then return r end
  local first = words[1]:gsub("[!.?]+$", "")
  if words[1] == "?" then first = "?" end
  local cmd = CMDS[first]
  local start = 2
  if not cmd then
    -- "1 3" or "virtue" on its own: spells for the player. Words that name no spell get the menu (maybe).
    cmd, start = "buff", 1
    r.maybe = not (first:match("^%d") or first == "all")
  end
  r.cmd = cmd
  if cmd == "buff" or cmd == "pet" then
    for i = start, #words do
      local w = words[i]:gsub("[!.]+$", "")
      if w == "all" or w == "everything" then r.all = true
      elseif w == "force" or w == "again" then r.force = true
      elseif w == "me" or w == "please" or w == "pls" or w == "plz" then -- (filler)
      elseif w == "pet" and cmd == "buff" and i == start then r.cmd = "pet"
      elseif w ~= "" then r.picks[#r.picks + 1] = w end
    end
    -- "buff" alone is a request for the menu
    if #r.picks == 0 and not r.all then r.cmd = "menu" end
  end
  return r
end

-- Which offers the picks name. offers: the menu's list, { n, name, alias } each, in menu order. Returns the
-- chosen offers in menu order (each once) and the words that named nothing.
function M.resolve(picks, all, offers)
  local chosen, unknown = {}, {}
  if all then
    for _, o in ipairs(offers) do chosen[o.n] = o end
  end
  -- the words together as one name or alias ("spirit of wolf")
  if #picks > 1 then
    local phrase = table.concat(picks, " ")
    for _, o in ipairs(offers) do
      if o.name:lower() == phrase or (o.alias and o.alias:lower() == phrase) then
        chosen[o.n] = o
        picks = {}
      end
    end
  end
  for _, w in ipairs(picks) do
    local found = {}
    local a, b = w:match("^(%d+)%-(%d+)$")
    if a then
      a, b = tonumber(a), tonumber(b)
      for _, o in ipairs(offers) do
        if o.n >= math.min(a, b) and o.n <= math.max(a, b) then found[#found + 1] = o end
      end
    elseif tonumber(w) then
      for _, o in ipairs(offers) do if o.n == tonumber(w) then found[#found + 1] = o end end
    else
      -- an alias, then a whole name, then the start of a name (at least 3 letters, one spell only)
      for _, o in ipairs(offers) do
        if o.alias and o.alias ~= "" and o.alias:lower() == w then found[#found + 1] = o end
      end
      if #found == 0 then
        for _, o in ipairs(offers) do if o.name:lower() == w then found[#found + 1] = o end end
      end
      if #found == 0 and #w >= 3 then
        local hits = {}
        for _, o in ipairs(offers) do
          local low = o.name:lower()
          if low:sub(1, #w) == w or low:find(" " .. w, 1, true) then hits[#hits + 1] = o end
        end
        if #hits == 1 then found = hits end
      end
      -- the initials, as players shorten spells ("sow": Spirit of Wolf), one spell only
      if #found == 0 and #w >= 2 then
        local hits = {}
        for _, o in ipairs(offers) do
          local ini = o.name:lower():gsub("%s+rk%.%s*%w+$", ""):gsub("(%w)%w*", "%1"):gsub("[^%w]", "")
          if ini == w then hits[#hits + 1] = o end
        end
        if #hits == 1 then found = hits end
      end
    end
    -- (short words are filler: "of", "the", "on")
    if #found == 0 and (#w >= 3 or tonumber(w)) then unknown[#unknown + 1] = w end
    for _, o in ipairs(found) do chosen[o.n] = o end
  end
  local out = {}
  for _, o in ipairs(offers) do if chosen[o.n] then out[#out + 1] = o end end
  return out, unknown
end

return M
