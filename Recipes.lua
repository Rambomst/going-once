-- Going Once: what your tracked recipes still need, for the Shopping list (Shopping.lua) and other addons
-- (GoingOnceAPI.GetWanted), and what their reagents cost, in the tracker's menu. Two settings, both off until turned
-- on; while they are off this file listens to nothing and shows nothing.
--
-- The mark is Blizzard's own Track Recipe checkbox: Blizzard keeps that list for each character and shows it in the
-- objective tracker, with one craft's reagents. Going Once adds how many crafts, in a Want box beside the checkbox.
-- Blizzard's Create box cannot say it: it only goes up to what the bags can make now.
local _, ns = ...

-- Reagents that vendors sell without limit, and the price of one in copper: these are not worth buying at the auction
-- house, where they are marked up. The reagents of every Forever craft that vendors were seen selling, with the price
-- from the game's item table (build 71619).
local VENDOR = {
	[159] = 5, -- Refreshing Spring Water
	[1179] = 25, -- Ice Cold Milk
	[1205] = 100, -- Melon Juice
	[1645] = 400, -- Moonberry Juice
	[1708] = 200, -- Sweet Nectar
	[2320] = 10, -- Coarse Thread
	[2321] = 100, -- Fine Thread
	[2324] = 25, -- Bleach
	[2325] = 1000, -- Black Dye
	[2594] = 1500, -- Flagon of Dwarven Honeymead
	[2596] = 120, -- Skin of Dwarven Stout
	[2604] = 50, -- Red Dye
	[2605] = 100, -- Green Dye
	[2678] = 2, -- Mild Spices
	[2692] = 40, -- Hot Spices
	[2723] = 50, -- Bottle of Dalaran Noir
	[2880] = 100, -- Weak Flux
	[2894] = 50, -- Rhapsody Malt
	[3030] = 1.5, -- Razor Arrow
	[3371] = 4, -- Empty Vial
	[3372] = 40, -- Leaded Vial
	[3466] = 2000, -- Strong Flux
	[3713] = 160, -- Soothing Spices
	[4289] = 50, -- Salt
	[4291] = 500, -- Silken Thread
	[4340] = 350, -- Gray Dye
	[4341] = 500, -- Yellow Dye
	[4342] = 2500, -- Purple Dye
	[4399] = 200, -- Wooden Stock
	[4400] = 2000, -- Heavy Stock
	[4470] = 38, -- Simple Wood
	[4536] = 5, -- Shiny Red Apple
	[4605] = 25, -- Red-speckled Mushroom
	[6217] = 124, -- Copper Rod
	[6260] = 50, -- Blue Dye
	[6261] = 1000, -- Orange Dye
	[6530] = 100, -- Nightcrawlers
	[8343] = 2000, -- Heavy Silken Thread
	[8766] = 800, -- Morning Glory Dew
	[8925] = 500, -- Crystal Vial
	[10284] = 200, -- Simple Flour
	[10290] = 2500, -- Pink Dye
	[10647] = 2000, -- Engineer's Ink
	[10648] = 500, -- Blank Parchment
	[11291] = 4500, -- Star Wood
	[14341] = 5000, -- Rune Thread
	[16583] = 10000, -- Demonic Figurine
	[17034] = 200, -- Maple Seed
	[17035] = 400, -- Stranglethorn Seed
	[17194] = 2, -- Holiday Spices
	[17196] = 50, -- Holiday Spirits
	[18256] = 6000, -- Imbued Vial
	[18567] = 150000, -- Elemental Flux
	[247786] = 10, -- Mote of Magic
	[272941] = 200000, -- Thick Logs
}

local MOST_CRAFTS = 999
-- Mail from the auction house lies in the mailbox for 30 days.
local MAIL_SECONDS = 30 * 86400
-- A purchase the mailbox does not show yet is still on its way this long.
local MAIL_TRAVEL = 60
-- The last player who whispered you is offered the cost for this long.
local WHISPER_SECONDS = 30 * 60
local MESSAGE_BYTES = 255

-- GoingOnceCharDB: want (crafts by recipe; 1 until it is set), bank (what the bank held when last open, by itemID) and
-- mail (what was bought or seen in the mailbox and not taken out, by itemID: { count, at, seen = the mailbox showed
-- all of it }). Only made with the Shopping list on.
local char
local reagentsOf = {}
local bankOpen, bankSeen = false, false
local mailOpen, mailPending = false, false
local wantBox
-- The last trade good purchase anyone confirmed; its success event does not name it.
local confirmed
-- Who whispered last: { name, at }.
local whisperer
local hookedBuys, hookedMenu = false, false
local events = CreateFrame("Frame")

-- Nil for a value the game keeps secret (in combat, for one).
local function Readable(value)
	if issecretvalue and issecretvalue(value) then
		return nil
	end
	return value
end

---------------------------------------------------------------------------------------------------------------
-- What the wanted recipes need
---------------------------------------------------------------------------------------------------------------

-- A recipe's reagents for one craft: { name, itemID = what it makes, makes = how many at least, [i] = { itemID,
-- quantity } }. The game gives them with the profession closed too, as for its own tracker.
local function Reagents(recipeID)
	local known = reagentsOf[recipeID]
	if known then
		return known
	end
	local schematic = C_TradeSkillUI.GetRecipeSchematic(recipeID, false)
	if not schematic or not schematic.reagentSlotSchematics then
		return nil
	end
	local makes = math.max(1, schematic.quantityMin or 1)
	local list = { name = schematic.name, itemID = schematic.outputItemID, makes = makes }
	for _, slot in ipairs(schematic.reagentSlotSchematics) do
		local reagent = slot.reagents and slot.reagents[1]
		if slot.required and slot.reagentType == Enum.CraftingReagentType.Basic and reagent and reagent.itemID then
			list[#list + 1] = { itemID = reagent.itemID, quantity = slot.quantityRequired }
		end
	end
	if #list > 0 then
		reagentsOf[recipeID] = list
	end
	return list
end

-- How many crafts of a tracked recipe to shop for: 1 until the Want box says otherwise, 0 once they are made.
local function Wanted(recipeID)
	return char and char.want[recipeID] or 1
end

local function Changed()
	ns.UpdateWantBox()
	ns.RefreshShopping()
end

local function SetWanted(recipeID, crafts)
	crafts = math.max(0, math.min(MOST_CRAFTS, crafts))
	if crafts ~= Wanted(recipeID) then
		char.want[recipeID] = crafts
		Changed()
	end
end

-- Units of an item you hold: in the bags, in the bank, and in the mailbox, where purchases go.
local function Held(itemID)
	local bags = Readable(C_Item.GetItemCount(itemID)) or 0
	local bank = (Readable(C_Item.GetItemCount(itemID, true, false, true)) or bags) - bags
	-- The bank may only be counted once it has been open since login: until then, what it held last time.
	if bank <= 0 and not bankSeen then
		bank = char.bank[itemID] or 0
	end
	local mail = char.mail[itemID]
	return bags, bank, mail and GetServerTime() - mail.at < MAIL_SECONDS and mail.count or 0
end

-- Every reagent the wanted recipes need, in the tracker's order: { itemID, need, have, missing, bags, bank, mail,
-- making, recipes = { { name, crafts, quantity } } }. Empty with the Shopping list off. A reagent that another wanted
-- recipe makes (a bolt of cloth) is not bought but made: that recipe's own reagents are on the list instead.
function ns.Needs()
	local list, byItem, making = {}, {}, {}
	if not char then
		return list
	end
	for _, recipeID in ipairs(C_TradeSkillUI.GetRecipesTracked(false)) do
		local crafts = Wanted(recipeID)
		local reagents = crafts > 0 and Reagents(recipeID)
		if reagents and reagents.itemID then
			making[reagents.itemID] = (making[reagents.itemID] or 0) + crafts * reagents.makes
		end
		for _, reagent in ipairs(reagents or {}) do
			local need = byItem[reagent.itemID]
			if not need then
				need = { itemID = reagent.itemID, need = 0, recipes = {} }
				byItem[reagent.itemID] = need
				list[#list + 1] = need
			end
			local quantity = reagent.quantity * crafts
			need.need = need.need + quantity
			need.recipes[#need.recipes + 1] = { name = reagents.name, crafts = crafts, quantity = quantity }
		end
	end
	for _, need in ipairs(list) do
		need.bags, need.bank, need.mail = Held(need.itemID)
		need.have = need.bags + need.bank + need.mail
		need.making = making[need.itemID] or 0
		need.missing = math.max(0, need.need - need.have - need.making)
	end
	return list
end

-- Why a reagent is not one to buy at the auction house: "vendor" sells it for less, "bound" when no one can list it.
function ns.Elsewhere(itemID)
	if VENDOR[itemID] then
		return "vendor"
	end
	local bind = select(14, C_Item.GetItemInfo(itemID))
	if bind == Enum.ItemBind.OnAcquire or bind == Enum.ItemBind.Quest then
		return "bound"
	end
end

-- GoingOnceAPI.GetWanted(): how many of each reagent your tracked recipes still need, by itemID, after your bags, bank
-- and mailbox. Empty while the Shopping list is off, so an addon that acts on it (Bulk Goods) needs no switch.
function GoingOnceAPI.GetWanted()
	local wanted = {}
	for _, need in ipairs(ns.Needs()) do
		if need.missing > 0 then
			wanted[need.itemID] = need.missing
		end
	end
	return wanted
end

---------------------------------------------------------------------------------------------------------------
-- The Want box, beside Blizzard's Track Recipe checkbox
---------------------------------------------------------------------------------------------------------------

local function ShownRecipe()
	local form = ProfessionsFrame.CraftingPage.SchematicForm
	local info = form:GetRecipeInfo()
	return info and info.recipeID, form
end

-- Shown while the open recipe is tracked and the checkbox itself shows (not for a linked or guild profession).
function ns.UpdateWantBox()
	if not wantBox then
		return
	end
	local recipeID, form = ShownRecipe()
	local shown = char ~= nil
		and recipeID ~= nil
		and form.TrackRecipeCheckbox:IsShown()
		and C_TradeSkillUI.IsRecipeTracked(recipeID, false)
	wantBox:SetShown(shown)
	if shown and wantBox:GetValue() ~= Wanted(recipeID) then
		wantBox.updating = true
		wantBox:SetValue(Wanted(recipeID))
		wantBox.updating = nil
	end
end

function ns.SetUpWantBox()
	if not char or not ProfessionsFrame then
		return
	end
	if wantBox then
		ns.UpdateWantBox()
		return
	end
	local form = ProfessionsFrame.CraftingPage.SchematicForm
	-- Blizzard's own number box, as beside Create; the footer left of the checkbox is empty.
	wantBox = CreateFrame("EditBox", "GoingOnceWantBox", form, "NumericInputSpinnerTemplate")
	wantBox:SetPoint("RIGHT", form.TrackRecipeCheckbox, "LEFT", -30, 0)
	wantBox:SetFrameLevel(form:GetFrameLevel() + 5)
	wantBox:SetMinMaxValues(0, MOST_CRAFTS)
	local label = wantBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	label:SetPoint("RIGHT", wantBox.DecrementButton, "LEFT", -2, 0)
	label:SetText("Want")
	wantBox.Label = label
	wantBox:SetOnValueChangedCallback(function(box, value)
		local recipeID = ShownRecipe()
		if recipeID and not box.updating then
			SetWanted(recipeID, value)
		end
	end)
	wantBox:SetScript("OnEnterPressed", EditBox_ClearFocus)
	wantBox:SetScript("OnEnter", function(box)
		GameTooltip:SetOwner(box, "ANCHOR_TOP")
		GameTooltip_SetTitle(GameTooltip, "How many to make")
		GameTooltip_AddNormalLine(
			GameTooltip,
			"Going Once's shopping list at the auction house buys the reagents for this many. It counts down as you make them.",
			true
		)
		GameTooltip:Show()
	end)
	wantBox:SetScript("OnLeave", GameTooltip_Hide)
	hooksecurefunc(form, "Init", ns.UpdateWantBox)
	ns.UpdateWantBox()
end

---------------------------------------------------------------------------------------------------------------
-- The bank and the mailbox
---------------------------------------------------------------------------------------------------------------

-- What the open bank holds, kept for later: the client may not count it before its first visit after a login.
local function KeepBank()
	if not char or not bankOpen then
		return
	end
	local held, slots = {}, 0
	for tab = Enum.BagIndex.CharacterBankTab_1, Enum.BagIndex.CharacterBankTab_9 do
		slots = slots + C_Container.GetContainerNumSlots(tab)
		for slot = 1, C_Container.GetContainerNumSlots(tab) do
			local info = C_Container.GetContainerItemInfo(tab, slot)
			if info and info.itemID then
				held[info.itemID] = (held[info.itemID] or 0) + (info.stackCount or 1)
			end
		end
	end
	if slots > 0 then
		char.bank = held
	end
	ns.RefreshShopping()
end

-- A purchase: it is in the mailbox now.
local function AddMail(itemID, quantity)
	if not char then
		return
	end
	local mail = char.mail[itemID]
	char.mail[itemID] = { count = (mail and mail.count or 0) + quantity, at = GetServerTime() }
	Changed()
end

-- The mailbox as it is, once open. It shows part of a full one, so what it does not show may still be there.
local function ReadMail()
	mailPending = false
	if not char or not mailOpen then
		return
	end
	local shown, total = GetInboxNumItems()
	shown = shown or 0
	local seen = {}
	for _, need in ipairs(ns.Needs()) do
		seen[need.itemID] = 0
	end
	for itemID in pairs(char.mail) do
		seen[itemID] = 0
	end
	for i = 1, shown do
		for attachment = 1, ATTACHMENTS_MAX_RECEIVE do
			local _, itemID, _, count = GetInboxItem(i, attachment)
			if itemID and seen[itemID] then
				seen[itemID] = seen[itemID] + (count or 1)
			end
		end
	end
	local now, complete = GetServerTime(), shown >= (total or 0)
	for itemID, count in pairs(seen) do
		local mail = char.mail[itemID]
		-- Fewer than expected: some may be out of sight in a full mailbox, or not there yet. Once all of it has shown,
		-- fewer means it was taken out.
		local waiting = mail
			and count < mail.count
			and (not complete or (not mail.seen and now - mail.at < MAIL_TRAVEL))
		if not waiting then
			char.mail[itemID] = count > 0 and { count = count, at = now, seen = true } or nil
		end
	end
	Changed()
end

-- One item bought by its auction, by this addon's Buy button.
function ns.OnBought(itemID, quantity)
	AddMail(itemID, quantity)
end

-- A trade good bought, by whichever addon's button.
function ns.OnCommodityBought()
	if confirmed then
		AddMail(confirmed.itemID, confirmed.quantity)
		confirmed = nil
	end
end

---------------------------------------------------------------------------------------------------------------
-- The cost, in the menu of a tracked recipe
---------------------------------------------------------------------------------------------------------------

-- Money for chat, which shows no coin icons: "38g 20s". Silver is enough from a gold up.
local function PlainMoney(copper)
	copper = math.floor(copper + 0.5)
	local gold, silver = math.floor(copper / 10000), math.floor(copper / 100) % 100
	if gold > 0 then
		return silver > 0 and string.format("%dg %ds", gold, silver) or gold .. "g"
	elseif silver > 0 then
		return silver .. "s"
	end
	return copper .. "c"
end

-- As many of the names as fit in `bytes`, with how many are left out.
local function Names(names, bytes)
	for shown = #names, 0, -1 do
		local text = table.concat(names, ", ", 1, shown)
		if shown < #names then
			text = text .. (shown > 0 and ", " or "") .. "+" .. (#names - shown) .. " more"
		end
		if #text <= bytes then
			return text
		end
	end
	return ""
end

-- What the reagents of the wanted crafts cost, all of them bought: { total, unpriced = how many reagents have no
-- price, seen = when the oldest auction price was, text = the line for chat }. The line names what has no price apart
-- from the total. Nil while the game has no reagents for the recipe.
local function Cost(recipeID)
	local reagents = Reagents(recipeID)
	if not reagents or #reagents == 0 then
		return nil
	end
	local crafts = math.max(1, Wanted(recipeID))
	local total, oldest, priced, others = 0, nil, {}, {}
	for _, reagent in ipairs(reagents) do
		local quantity = reagent.quantity * crafts
		local price, seen = VENDOR[reagent.itemID], nil
		if not price then
			price, seen = ns.LatestPrice(reagent.itemID)
		end
		total = total + (price or 0) * quantity
		if seen and (not oldest or seen < oldest) then
			oldest = seen
		end
		local list = price and priced or others
		list[#list + 1] = quantity .. " " .. (C_Item.GetItemNameByID(reagent.itemID) or ("item " .. reagent.itemID))
	end
	local link = reagents.itemID and reagents.itemID > 0 and select(2, C_Item.GetItemInfo(reagents.itemID))
		or C_TradeSkillUI.GetRecipeLink(recipeID)
		or reagents.name
	local text = link .. (crafts > 1 and (" x" .. crafts) or "") .. ": mats "
	if #priced > 0 then
		text = text .. "about " .. PlainMoney(total)
		-- Room for the rest to say how much it leaves out, at least.
		text = text .. " (" .. Names(priced, MESSAGE_BYTES - #text - 3 - (#others > 0 and 60 or 0)) .. ")"
	end
	if #others > 0 then
		text = text .. (#priced > 0 and " plus " or "")
		text = text .. Names(others, MESSAGE_BYTES - #text)
	end
	return { total = total, unpriced = #others, seen = oldest, text = text }
end

-- The recipe whose menu is opening: the tracker does not say, but the menu opens from a click on its block.
local function MenuRecipe()
	for _, frame in ipairs(GetMouseFoci()) do
		for _ = 1, 3 do
			if not frame or frame:IsForbidden() then
				break
			end
			if frame.parentModule == ProfessionsRecipeTracker and type(frame.id) == "number" then
				-- A recraft's block has its recipe's number below zero.
				return frame.id > 0 and frame.id or nil
			end
			frame = frame:GetParent()
		end
	end
end

-- Who may be asking: the last player who whispered, and your target.
local function Recipients()
	local names = {}
	if whisperer and GetTime() - whisperer.at < WHISPER_SECONDS then
		names[1] = whisperer.name
	end
	if UnitIsPlayer("target") and not UnitIsUnit("target", "player") and UnitIsFriend("player", "target") then
		local name = Readable(GetUnitName("target", true))
		if name and name ~= names[1] then
			names[#names + 1] = name
		end
	end
	return names
end

local function AddCostEntries(_, root)
	local recipeID = ns.db.craftCost and MenuRecipe()
	if not recipeID then
		return
	end
	local cost = Cost(recipeID)
	if not cost then
		return
	end
	local price = cost.total > 0 and ns.Money(cost.total) or "no prices yet"
	if cost.total > 0 and cost.unpriced > 0 then
		price = string.format("%s, %d with no price", price, cost.unpriced)
	end
	if cost.seen and GetServerTime() - cost.seen >= 86400 then
		price = price .. ", prices from " .. ns.Ago(GetServerTime() - cost.seen)
	end
	root:CreateDivider()
	for _, name in ipairs(Recipients()) do
		root:CreateButton(string.format("Whisper the cost to %s (%s)", name, price), function()
			C_ChatInfo.SendChatMessage(cost.text, "WHISPER", nil, name)
		end)
	end
	root:CreateButton(string.format("Put the cost in chat (%s)", price), function()
		ChatFrameUtil.OpenChat(cost.text)
	end)
end

---------------------------------------------------------------------------------------------------------------
-- Events: only the ones the settings that are on need
---------------------------------------------------------------------------------------------------------------

local SHOPPING_EVENTS = {
	"TRACKED_RECIPE_UPDATE",
	"BANKFRAME_OPENED",
	"BANKFRAME_CLOSED",
	"BAG_UPDATE_DELAYED",
	"MAIL_SHOW",
	"MAIL_CLOSED",
	"MAIL_INBOX_UPDATE",
}

local handlers = {}

-- A recipe tracked anew starts at one craft, or at as many as the other wanted recipes need of what it makes. One that
-- has a count keeps it: the game may say again what it tracks, after a login for one.
function handlers.TRACKED_RECIPE_UPDATE(recipeID, tracked)
	local reagents = tracked and not char.want[recipeID] and Reagents(recipeID)
	if not tracked then
		char.want[recipeID] = nil
	end
	for _, need in ipairs(reagents and ns.Needs() or {}) do
		if need.itemID == reagents.itemID then
			local crafts = math.ceil((need.need - need.have) / reagents.makes)
			if crafts > 1 then
				char.want[recipeID] = math.min(MOST_CRAFTS, crafts)
			end
		end
	end
	Changed()
end

-- A craft made counts down the Want box.
function handlers.UNIT_SPELLCAST_SUCCEEDED(_, _, spellID)
	spellID = Readable(spellID)
	if spellID and Wanted(spellID) > 0 and C_TradeSkillUI.IsRecipeTracked(spellID, false) then
		SetWanted(spellID, Wanted(spellID) - 1)
	end
end

function handlers.BANKFRAME_OPENED()
	bankOpen, bankSeen = true, true
	-- Its contents may take a moment to come.
	C_Timer.After(0.5, KeepBank)
end

function handlers.BANKFRAME_CLOSED()
	bankOpen = false
end

function handlers.BAG_UPDATE_DELAYED()
	KeepBank()
	ns.RefreshShopping()
end

function handlers.MAIL_SHOW()
	mailOpen = true
end

function handlers.MAIL_CLOSED()
	mailOpen = false
end

-- Sent for every mail an "open all" takes, so read once it goes quiet.
function handlers.MAIL_INBOX_UPDATE()
	if not mailPending then
		mailPending = true
		C_Timer.After(0.2, ReadMail)
	end
end

function handlers.CHAT_MSG_WHISPER(_, name)
	name = Readable(name)
	if name then
		whisperer = { name = name, at = GetTime() }
	end
end

events:SetScript("OnEvent", function(_, event, ...)
	handlers[event](...)
end)

-- Turns on what the settings ask for, and off what they do not: at login, and whenever one changes.
function ns.RecipeSettingsChanged()
	local db = ns.db
	if db.shoppingList and not char then
		GoingOnceCharDB = GoingOnceCharDB or {}
		char = GoingOnceCharDB
		char.want, char.bank, char.mail = char.want or {}, char.bank or {}, char.mail or {}
		for _, event in ipairs(SHOPPING_EVENTS) do
			events:RegisterEvent(event)
		end
		events:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
		if not hookedBuys then
			hookedBuys = true
			hooksecurefunc(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(itemID, quantity)
				confirmed = { itemID = itemID, quantity = quantity }
			end)
		end
	elseif not db.shoppingList and char then
		char = nil
		for _, event in ipairs(SHOPPING_EVENTS) do
			events:UnregisterEvent(event)
		end
		events:UnregisterEvent("UNIT_SPELLCAST_SUCCEEDED")
	end
	if db.craftCost then
		events:RegisterEvent("CHAT_MSG_WHISPER")
		if not hookedMenu then
			hookedMenu = true
			Menu.ModifyMenu("MENU_PROFESSIONS_RECIPE_TRACKER", AddCostEntries)
		end
	else
		events:UnregisterEvent("CHAT_MSG_WHISPER")
		whisperer = nil
	end
	ns.SetUpWantBox()
	ns.UpdateWantBox()
	ns.SetUpShopping()
	ns.RefreshShopping()
end
