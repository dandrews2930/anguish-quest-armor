-- Shared by the four Tier 2 armor specialists. All links use fixed recipe
-- keys. Never accept item IDs or quantities from a client's message.
local armor = {}
local pending_key = "anguish_armor_pending"
local xp = 100000

-- Keep this order in sync with the class reward and material lists.
local slots = {
    {key="head",  label="Head",  token=51475, count=2},
    {key="arms",  label="Arms",  token=51479, count=2},
    {key="wrist", label="Wrist", token=51480, count=2},
    {key="hands", label="Hands", token=51481, count=2},
    {key="chest", label="Chest", token=51476, count=3},
    {key="legs",  label="Legs",  token=51477, count=3},
    {key="feet",  label="Feet",  token=51478, count=2},
}

local function ally(e)
    return e.other:GetFaction(e.self) <= 1
end

local function tell(e, smith, text)
    e.other:Message(15, smith.name .. " says, '" .. text .. "'")
end

local function link(smith, action, label)
    return "[" .. eq.say_link("anguish " .. smith.kind .. " " .. action, true, label) .. "]"
end

local function classes(e, smith)
    local choices = {}
    for _, row in ipairs(smith.classes) do
        choices[#choices+1] = link(smith, row.key, row.name)
    end
    tell(e, smith, "Which class should I make " .. smith.kind .. " armor for? "
        .. table.concat(choices, " ") .. "  " .. link(smith, "story", "My story"))
end

local function show_slots(e, smith, row)
    local choices = {}
    for _, slot in ipairs(slots) do
        choices[#choices+1] = link(smith, row.key .. " " .. slot.key, slot.label)
    end
    tell(e, smith, row.name .. " armor. Which slot? " .. table.concat(choices, " ")
        .. "  " .. link(smith, "classes", "Change class"))
end

-- Mirror Client::CheckLoreConflict, including equipped items and the bank.
-- Wrist pieces without a lore restriction can be crafted more than once.
local function reward_problem(client, reward)
    local item = Item(reward)
    if item:ID() ~= reward then return "I cannot find this armor in the item database." end
    local group = item:LoreGroup()
    if not item:LoreFlag() or group == 0 then return end
    local where = 255 - InventoryWhere.SharedBank
    local inv = client:GetInventory()
    if (group == -1 and inv:HasItem(reward, 0, where) ~= -1)
        or (group ~= -1 and inv:HasItemByLoreGroup(group, where) ~= -1) then
        return "You already own this lore item or another item in its lore group. Check your bank too."
    end
end

-- Count and remove from exactly the same slots. CountItem and RemoveItem
-- also visit bank slots on this server. Do not touch those, gear or cursor.
local function units(inst)
    if not inst.valid then return 0 end
    return inst:IsStackable() and math.max(0, inst:GetCharges()) or 1
end

local function inventory(client, slot, material)
    local inv = client:GetInventory()
    local parts = {
        {id=slot.token, need=1, have=0},
        {id=material, need=slot.count, have=0},
    }
    local wanted = {[slot.token]=parts[1], [material]=parts[2]}
    local plan = {}
    local function scan(first, last)
        for pos = first, last do
            local part = wanted[client:GetItemIDAt(pos)]
            if part then
                local inst = inv:GetItem(pos)
                local count = units(inst)
                local take = math.min(count, part.need - part.have)
                if take > 0 then
                    plan[#plan+1] = {pos=pos, id=part.id, before=count, take=take, stack=inst:IsStackable()}
                end
                part.have = part.have + count
            end
        end
    end
    scan(Slot.GeneralBegin, Slot.GeneralEnd)
    scan(Slot.GeneralBagsBegin, Slot.GeneralBagsEnd)
    return parts, plan
end

local function ingredients(parts)
    local lines = {}
    for _, part in ipairs(parts) do
        local missing = part.need - part.have
        local info = "have " .. part.have
        if missing > 0 then info = info .. ", missing " .. missing end
        lines[#lines+1] = part.need .. " x " .. eq.item_link(part.id) .. " (" .. info .. ")"
    end
    return table.concat(lines, " and ")
end

local function check(e, parts, reward)
    if not ally(e) then return "You must be Ally with my faction." end
    for _, part in ipairs(parts) do
        if part.have < part.need then return "You still need materials in your inventory." end
    end
    if e.other:GetInventory():GetItem(Slot.Cursor).valid then return "Clear your cursor to receive the armor." end
    return reward_problem(e.other, reward)
end

-- The Lua deletion API returns void. Verify each debit. If an operation
-- fails, return only units observed to have been removed, without giving XP.
local function exchange(client, plan, reward)
    local inv = client:GetInventory()
    local function refund()
        for _, entry in ipairs(plan) do
            if entry.removed and entry.removed > 0 then
                if entry.stack then client:SummonItem(entry.id, entry.removed)
                else client:SummonItem(entry.id) end
            end
        end
        return false
    end
    for _, entry in ipairs(plan) do
        local inst = inv:GetItem(entry.pos)
        if not inst.valid or inst:GetID() ~= entry.id or units(inst) ~= entry.before then
            return refund()
        end
        local ok = pcall(client.DeleteItemInInventory, client, entry.pos, entry.stack and entry.take or 0, true)
        local after = inv:GetItem(entry.pos)
        local left = after.valid and after:GetID() == entry.id and units(after) or 0
        entry.removed = entry.before - left
        if not ok or entry.removed ~= entry.take then return refund() end
    end
    -- Use the empty cursor so even a player with full bags gets the piece.
    -- Check the actual slot even if a binding reports an error after delivery.
    pcall(client.SummonItem, client, reward)
    if client:GetItemIDAt(Slot.Cursor) ~= reward then return refund() end
    return true
end

local function recipe(e, smith, row, index, crafting)
    local client = e.other
    local slot, reward = slots[index], row.rewards[index]
    local action = row.key .. " " .. slot.key
    local back = link(smith, row.key, "Other slots") .. " " .. link(smith, "classes", "Change class")
    local confirm = e.self:GetID() .. ":" .. smith.kind .. ":" .. action .. ":"
    local pending = client:GetEntityVariable(pending_key) or ""
    client:DeleteEntityVariable(pending_key)
    if crafting then
        local expiry = tonumber(pending:sub(#confirm + 1))
        if pending:sub(1, #confirm) ~= confirm or not expiry or os.time() >= expiry then
            tell(e, smith, "Please review the recipe again. " .. link(smith, action, "Review") .. " " .. back)
            return
        end
    end

    local parts, plan = inventory(client, slot, smith.materials[index])
    local problem = check(e, parts, reward)
    local title = row.name .. " / " .. slot.label .. "  " .. eq.item_link(reward)
    if crafting and not problem then
        if not exchange(client, plan, reward) then
            tell(e, smith, "The exchange failed. Check your inventory and cursor for returned materials. " .. back)
            return
        end
        client:QuestReward(e.self, 0, 0, 0, 0, 0, xp)
        tell(e, smith, "I made " .. title .. " for you. Take it from your cursor. " .. back)
        return
    end

    local faction = ally(e) and "Ally faction met" or "Ally faction required"
    local prompt
    if problem then
        prompt = problem .. " " .. link(smith, action, "Check again")
    else
        client:SetEntityVariable(pending_key, confirm .. (os.time() + 120))
        prompt = "Use these materials? " .. link(smith, action .. " craft", "Craft")
    end
    tell(e, smith, title .. ". " .. faction .. ". Bring " .. ingredients(parts)
        .. ". " .. prompt .. " " .. back)
end

function armor.say(e, smith)
    local message = e.message:lower():match("^%s*(.-)%s*$")
    if message:match("^hail%f[%A]") or message == "anguish" then
        e.other:DeleteEntityVariable(pending_key)
        classes(e, smith)
        return true
    end
    local kind, action = message:match("^anguish (%a+) (.+)$")
    if not kind then return false end
    if kind ~= smith.kind then
        tell(e, smith, "That link belongs to another specialist. " .. link(smith, "classes", "Choose class"))
        return true
    end
    for _, row in ipairs(smith.classes) do
        for i, slot in ipairs(slots) do
            local key = row.key .. " " .. slot.key
            if action == key or action == key .. " craft" then
                recipe(e, smith, row, i, action ~= key)
                return true
            end
        end
        if action == row.key then
            e.other:DeleteEntityVariable(pending_key)
            show_slots(e, smith, row)
            return true
        end
    end
    e.other:DeleteEntityVariable(pending_key)
    if action == "story" then return false end
    classes(e, smith)
    return true
end

-- Keep traditional hand-ins for the player's own class. Never accept a
-- trade for an unsupported class, or when the menu is awaiting a click.
function armor.trade(e, smith)
    local items = require("items")
    local client = e.other
    local pending = client:GetEntityVariable(pending_key) or ""
    local expires = tonumber(pending:match(":(%d+)$")) or 0
    local row, done
    for _, candidate in ipairs(smith.classes) do
        if candidate.name == client:Class() then row = candidate break end
    end
    if expires > os.time() or not row then
        tell(e, smith, "Keep the pieces in your bags and use the menu. " .. link(smith, "classes", "Choose class"))
    elseif ally(e) or client:GetGM() then
        for i, slot in ipairs(slots) do
            local required = {item1=slot.token}
            for n = 1, slot.count do required["item" .. (n+1)] = smith.materials[i] end
            local problem = reward_problem(client, row.rewards[i])
            if not problem and items.check_turn_in(e.trade, required) then
                client:QuestReward(e.self, 0, 0, 0, 0, row.rewards[i], xp)
                done = slot.key
                break
            end
        end
    end
    items.return_items(e.self, client, e.trade)
    return done
end

return armor
