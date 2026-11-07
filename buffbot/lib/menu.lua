-- The menu a player gets by tell: the offered spells by number, what can go on a pet, and how to ask. Every tell
-- costs one of the few the server allows a minute (lib/limiter.lua), so the menu is packed into as few as it fits:
-- page 1 first, "more" for the next.
local M = {}

-- The short name a spell is listed by: its alias, else its name without a rank ("Rk. II").
function M.label(o)
  if o.alias and o.alias ~= "" then return o.alias end
  return (o.name:gsub("%s+Rk%.%s*%w+$", ""))
end

local function joined(list) return table.concat(list, ", ") end

-- The pages of the menu, each at most max_len characters. offers: { n, name, alias, pets } in menu order.
function M.pages(offers, max_len, opts)
  opts = opts or {}
  if #offers == 0 then return { "Sorry, I have no buffs to offer right now." } end
  local pet = {}
  for _, o in ipairs(offers) do if o.pets then pet[#pet + 1] = tostring(o.n) end end
  local hint = "Tell me: " .. (#offers > 1 and "buff 1 2" or "buff 1") .. (#pet > 0 and (", pet " .. pet[1]) or "") ..
    (#offers > 1 and ", buff all." or ".")
  local tail = (#pet > 0 and (" Pet: " .. (#pet == #offers and "all" or table.concat(pet, " ")) .. ".") or "")
    .. " " .. hint
  if opts.guild_first then tail = tail .. " Guild first." end
  local pages, cur = {}, {}
  local head = "Buffs: "
  local function close(last)
    local more = last and "" or " (more)"
    pages[#pages + 1] = head .. joined(cur) .. "." .. more .. (#pages == 0 and tail or "")
    cur = {}
    head = "More: "
  end
  for i, o in ipairs(offers) do
    local item = o.n .. " " .. M.label(o)
    local try = {}
    for _, c in ipairs(cur) do try[#try + 1] = c end
    try[#try + 1] = item
    local rest = (#pages == 0) and tail or ""
    local len = #head + #joined(try) + 1 + #rest + 7
    if #cur > 0 and len > max_len then close(false) end
    cur[#cur + 1] = item
    if i == #offers then close(true) end
  end
  return pages
end

return M
