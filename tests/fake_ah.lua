-- A stand-in for Forever's auction house server, behind the sim's documented C_AuctionHouse stubs. It answers
-- after a short latency, enforces the rules the addon relies on (a bid only on an auction from the last item
-- search, a commodity purchase only after its quote), and logs every call so tests can check them.
local Fake = {}
Fake.__index = Fake

local function keyOf(itemKey)
	return string.format(
		"%d:%d:%d:%d",
		itemKey.itemID,
		itemKey.itemLevel or 0,
		itemKey.itemSuffix or 0,
		itemKey.battlePetSpeciesID or 0
	)
end
Fake.keyOf = keyOf

-- spec.items: { { itemID, name, itemLevel?, auctions = { { id, buyout?, own?, account?, quantity? } } } }. An
-- auction with a quantity is several items at one price in one row, as Forever lists them (330 Red Mageweave Bags in
-- 12 rows, 2026-12-07): its buyout is one item's, and a bid buys one.
-- spec.commodities: { { itemID, name, tiers = { { unitPrice, quantity, own? } } } }
-- spec.browseRefreshOnSearch: every item search also refreshes the browse results, as Forever's server does;
-- spec.browseRefreshDelay: seconds after the search's answer that the refresh comes (default: with the answer).
-- spec.secondAnswer: seconds after its first answer that an item search is answered again (0.13 to 0.58 s in game,
-- 2026-11-18). spec.browseAnswer: seconds until a browse search is answered (default: latency).
-- spec.buyAnswer: seconds until a bid or confirm is answered (default: latency); spec.buySilent: never answered.
-- spec.strayError: an error code sent right after each bid or confirm that still goes through.
-- A bid whose amount has copper in it is always answered with "Internal auction error" and still goes through, as
-- on Forever's server (all 4 such buyouts logged in game, 2026-11-15 to 18). self.errors counts the errors sent.
-- spec.wonNotice: a bought auction also gets the "You won an auction" notification; spec.noCompletedEvent drops
-- AUCTION_HOUSE_PURCHASE_COMPLETED.
-- spec.browsePage: rows in each page of a browse search's answer (default: all at once); the rest come one page per
-- RequestMoreBrowseResults, with AUCTION_HOUSE_BROWSE_RESULTS_ADDED. spec.browseLostPages: how many page requests
-- go unanswered first.
-- spec.bags: what bag 0 holds, slot by slot: { { itemID, count, name?, commodity?, bound?, vendor?, quality? } };
-- spec.reagentBag: the same for an equipped reagent bag (bag 5). Posting takes from them and lists what it posts as
-- your own. spec.postWarning: a post needs its confirmation, as before the weekly maintenance; spec.postError: the
-- server takes no posts; spec.postRefuse: an error code a post is answered with.
-- spec.known: { { itemID, name, bind? } }, items the client knows that no one lists here (bind 1: soulbound when
-- picked up). spec.bank: what the bank holds, as spec.bags; with spec.bankUncounted the client only counts it once it
-- has been open. What is bought lands in the mailbox (self.mail); spec.mail puts something in it first, and
-- spec.mailShown is how many mails the inbox shows at once.
-- spec.recipes: { { id, name, makes, reagents = { { itemID, count } } } }, of a Tailoring the player has;
-- spec.tracked: the recipe IDs ticked with Track Recipe.
function Fake.install(sim, spec)
	local self = setmetatable({}, Fake)
	self.sim = sim
	self.latency = spec.latency or 0.1
	self.money = spec.money or 1000000
	self.throttleReady = true
	self.calls = {}
	self.errors = 0
	self.queue = {}
	self.searched = {}
	self.lastSearch = nil
	self.browseRefreshOnSearch = spec.browseRefreshOnSearch
	self.browseRefreshDelay = spec.browseRefreshDelay
	self.secondAnswer = spec.secondAnswer
	self.browseAnswer = spec.browseAnswer
	self.silentRepeatSearch = spec.silentRepeatSearch
	self.buyAnswer = spec.buyAnswer
	self.buySilent = spec.buySilent
	self.strayError = spec.strayError
	self.wonNotice = spec.wonNotice
	self.noCompletedEvent = spec.noCompletedEvent
	self.browsePage = spec.browsePage
	self.browseLostPages = spec.browseLostPages or 0
	self.postWarning = spec.postWarning
	self.postError = spec.postError
	self.postRefuse = spec.postRefuse
	self.multisell = spec.multisell
	self.multisellStop = spec.multisellStop
	self.nextAuctionID = 90000
	self.items, self.commodities, self.info = {}, {}, {}
	for _, item in ipairs(spec.items or {}) do
		local itemKey =
			{ itemID = item.itemID, itemLevel = item.itemLevel or 0, itemSuffix = 0, battlePetSpeciesID = 0 }
		item.itemKey = itemKey
		self.items[keyOf(itemKey)] = item
		self.info[item.itemID] = { name = item.name, isCommodity = false, isEquipment = true }
	end
	for _, c in ipairs(spec.commodities or {}) do
		c.itemKey = { itemID = c.itemID, itemLevel = c.itemLevel or 0, itemSuffix = 0, battlePetSpeciesID = 0 }
		self.commodities[c.itemID] = c
		self.info[c.itemID] = { name = c.name, isCommodity = true, isEquipment = false }
	end
	for _, k in ipairs(spec.known or {}) do
		self.info[k.itemID] = { name = k.name, isCommodity = true, isEquipment = false, bind = k.bind }
	end
	local function fill(list)
		local bag = {}
		for slot, b in ipairs(list) do
			bag[slot] = { itemID = b.itemID, count = b.count or 1, bound = b.bound, quality = b.quality }
			local info = self.info[b.itemID]
			if not info then
				info = {
					name = b.name or ("Item " .. b.itemID),
					isCommodity = b.commodity == true,
					isEquipment = not b.commodity,
				}
				self.info[b.itemID] = info
			end
			info.vendor = b.vendor or info.vendor
		end
		return bag
	end
	-- Slot by slot, by bag ID.
	self.bags = { [0] = fill(spec.bags or {}), [5] = spec.reagentBag and fill(spec.reagentBag) }
	-- The bank's first tab is bag 6.
	self.bags[6] = spec.bank and fill(spec.bank)
	self.bankCounted = not spec.bankUncounted
	self.mail = spec.mail or {}
	self.mailShown = spec.mailShown or 50

	local impl = sim.impl
	local function log(name, ...)
		self.calls[#self.calls + 1] =
			{ name = name, args = { ... }, hardware = sim.hardwareInput, taint = sim.taint.current }
	end
	local function api(name, f)
		impl["C_AuctionHouse." .. name] = function(...)
			log(name, ...)
			return f(...)
		end
	end

	-- Item data the client holds for real items; Blizzard's item display needs it to know what it shows.
	local function itemLink(itemID)
		local name = self.info[itemID] and self.info[itemID].name or ("Item " .. itemID)
		return string.format("|cff1eff00|Hitem:%d::::::::60:::::::::|h[%s]|h|r", itemID, name)
	end
	local function idOf(item)
		if type(item) == "number" then
			return item
		end
		return tonumber(tostring(item):match("item:(%d+)"))
	end
	impl["C_Item.GetItemInfo"] = function(item)
		local itemID = idOf(item)
		local info = itemID and self.info[itemID]
		if not info then
			return nil
		end
		local stack = info.isCommodity and 20 or 1
		return info.name,
			itemLink(itemID),
			2,
			20,
			1,
			"Trade Goods",
			"Parts",
			stack,
			"",
			134400,
			info.vendor or 100,
			7,
			0,
			info.bind or 0
	end
	impl["C_Item.GetItemInfoInstant"] = function(item)
		local itemID = idOf(item)
		if not itemID or not self.info[itemID] then
			return nil
		end
		return itemID, "Trade Goods", "Parts", "", 134400, 7, 0
	end
	impl["C_Item.GetItemNameByID"] = function(item)
		local itemID = idOf(item)
		return itemID and self.info[itemID] and self.info[itemID].name or nil
	end
	impl["C_Item.GetItemQualityByID"] = function(item)
		local itemID = idOf(item)
		return itemID and self.info[itemID] and 2 or nil
	end
	impl["C_Item.GetItemIconByID"] = function()
		return 134400
	end
	impl["C_Item.DoesItemExistByID"] = function(item)
		local itemID = idOf(item)
		return itemID ~= nil and self.info[itemID] ~= nil
	end
	impl["C_Item.IsItemDataCachedByID"] = impl["C_Item.DoesItemExistByID"]

	impl.GetMoney = function()
		return self.money
	end
	api("IsThrottledMessageSystemReady", function()
		return self.throttleReady
	end)
	api("HasFavorites", function()
		return spec.hasFavorites == true
	end)
	api("SupportsCopperValues", function()
		return true
	end)
	api("HasFullBrowseResults", function()
		return not self.browseRest or #self.browseRest == 0
	end)
	api("GetItemKeyInfo", function(itemKey)
		local info = itemKey and self.info[itemKey.itemID]
		if not info then
			return nil
		end
		return {
			itemID = itemKey.itemID,
			battlePetSpeciesID = 0,
			itemName = info.name,
			quality = 2,
			iconFileID = 134400,
			isPet = false,
			isCommodity = info.isCommodity,
			isEquipment = info.isEquipment,
		}
	end)
	api("MakeItemKey", function(itemID, itemLevel, itemSuffix, battlePetSpeciesID)
		return {
			itemID = itemID,
			itemLevel = itemLevel or 0,
			itemSuffix = itemSuffix or 0,
			battlePetSpeciesID = battlePetSpeciesID or 0,
		}
	end)
	api("SendBrowseQuery", function()
		self.browseGen = (self.browseGen or 0) + 1
		local gen = self.browseGen
		self:after(function()
			if gen ~= self.browseGen then
				return
			end
			local all = self:browseResults()
			local first = self.browsePage or #all
			self.browse, self.browseRest = {}, {}
			for i, row in ipairs(all) do
				local list = i <= first and self.browse or self.browseRest
				list[#list + 1] = row
			end
			self:fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
		end, self.browseAnswer)
	end)
	-- Favorites: the rows of the items spec.favorites names, answered as a browse search is. With spec.hasFavorites
	-- Blizzard's frame searches for them itself as it opens.
	api("SearchForFavorites", function()
		self.browseGen = (self.browseGen or 0) + 1
		local gen = self.browseGen
		self:after(function()
			if gen ~= self.browseGen then
				return
			end
			self.browse, self.browseRest = {}, {}
			local favorite = {}
			for _, itemID in ipairs(spec.favorites or {}) do
				favorite[itemID] = true
			end
			for _, row in ipairs(self:browseResults()) do
				if favorite[row.itemKey.itemID] then
					self.browse[#self.browse + 1] = row
				end
			end
			self:fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
		end, self.browseAnswer)
	end)
	api("RequestMoreBrowseResults", function()
		if self.browseLostPages > 0 then
			self.browseLostPages = self.browseLostPages - 1
			return
		end
		local gen = self.browseGen
		self:after(function()
			if gen ~= self.browseGen or not self.browseRest or #self.browseRest == 0 then
				return
			end
			local added = {}
			for _ = 1, math.min(self.browsePage or #self.browseRest, #self.browseRest) do
				local row = table.remove(self.browseRest, 1)
				self.browse[#self.browse + 1] = row
				added[#added + 1] = row
			end
			self:fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", added)
		end)
	end)
	-- The client holds the results of the last browse search answered; an item search only refreshes its own row.
	api("GetBrowseResults", function()
		local out = {}
		for i, result in ipairs(self.browse or {}) do
			out[i] = {
				itemKey = result.itemKey,
				totalQuantity = result.totalQuantity,
				minPrice = result.minPrice,
				containsOwnerItem = result.containsOwnerItem,
			}
		end
		return out
	end)
	api("SendSearchQuery", function(itemKey)
		local key = keyOf(itemKey)
		local repeated = self.searched[key]
		self.searched[key] = true
		self.lastSearch = key
		-- A search while a quote is open spoils it (auxForever, "Internal auction error").
		if self.quote then
			self.quote.spoiled = true
		end
		if repeated and self.silentRepeatSearch then
			return
		end
		local function answer()
			if self.commodities[itemKey.itemID] then
				self:fire("COMMODITY_SEARCH_RESULTS_UPDATED", itemKey.itemID)
			else
				self:fire("ITEM_SEARCH_RESULTS_UPDATED", itemKey, nil)
			end
		end
		local function refresh()
			for _, fresh in ipairs(self:browseResults()) do
				for i, held in ipairs(self.browse or {}) do
					if keyOf(held.itemKey) == key and keyOf(fresh.itemKey) == key then
						self.browse[i] = fresh
					end
				end
			end
			self:fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
		end
		self:after(function()
			answer()
			if self.browseRefreshOnSearch and not self.browseRefreshDelay then
				refresh()
			end
		end)
		if self.browseRefreshOnSearch and self.browseRefreshDelay then
			self:after(refresh, self.latency + self.browseRefreshDelay)
		end
		if self.secondAnswer then
			self:after(answer, self.latency + self.secondAnswer)
		end
	end)
	api("HasSearchResults", function(itemKey)
		return self.searched[keyOf(itemKey)] == true
	end)
	api("GetNumItemSearchResults", function(itemKey)
		local item = self.items[keyOf(itemKey)]
		return item and #item.auctions or 0
	end)
	api("GetItemSearchResultInfo", function(itemKey, index)
		local item = self.items[keyOf(itemKey)]
		local a = item and self:sortedAuctions(item)[index]
		if not a then
			return nil
		end
		return {
			itemKey = item.itemKey,
			owners = {},
			totalNumberOfOwners = 1,
			timeLeft = 0,
			auctionID = a.id,
			quantity = a.quantity or 1,
			containsOwnerItem = a.own == true,
			containsAccountItem = a.account == true,
			containsSocketedItem = false,
			buyoutAmount = a.buyout,
			minBid = a.bid,
		}
	end)
	api("HasFullItemSearchResults", function()
		return true
	end)
	api("RequestMoreItemSearchResults", function()
		return true
	end)
	api("GetNumCommoditySearchResults", function(itemID)
		local c = self.commodities[itemID]
		return c and #c.tiers or 0
	end)
	api("GetCommoditySearchResultInfo", function(itemID, index)
		local c = self.commodities[itemID]
		local t = c and c.tiers[index]
		if not t then
			return nil
		end
		return {
			itemID = itemID,
			quantity = t.quantity,
			unitPrice = t.unitPrice,
			auctionID = itemID * 100 + index,
			owners = {},
			totalNumberOfOwners = 1,
			numOwnerItems = t.own or 0,
			containsOwnerItem = (t.own or 0) > 0,
			containsAccountItem = false,
		}
	end)
	api("HasFullCommoditySearchResults", function()
		return true
	end)
	local function refuse(code)
		self.errors = self.errors + 1
		self:after(function()
			self:fire("AUCTION_HOUSE_SHOW_ERROR", code)
		end)
	end
	-- What the server sends once a bid or confirm went through.
	local function bought(...)
		local events = { ... }
		if self.strayError then
			refuse(self.strayError)
		end
		if self.buySilent then
			return
		end
		self:after(function()
			for _, event in ipairs(events) do
				self:fire(unpack(event))
			end
			self:fire("PLAYER_MONEY")
		end, self.buyAnswer)
	end
	local errors = sim.G.Enum.AuctionHouseError
	api("PlaceBid", function(auctionID, amount)
		for key, item in pairs(self.items) do
			for i, a in ipairs(item.auctions) do
				if a.id == auctionID then
					-- The server only knows auctions from the last item search.
					if self.lastSearch ~= key then
						return refuse(errors.ItemNotFound)
					elseif a.own then
						return refuse(errors.BidOwn)
					elseif not a.buyout or amount < a.buyout then
						return refuse(errors.HigherBid)
					elseif amount > self.money then
						return refuse(errors.NotEnoughMoney)
					end
					if amount % 100 ~= 0 then
						refuse(errors.DatabaseError)
					end
					if (a.quantity or 1) > 1 then
						a.quantity = a.quantity - 1
					else
						table.remove(item.auctions, i)
					end
					self.money = self.money - amount
					self.mail[#self.mail + 1] = { itemID = item.itemID, count = 1 }
					local events = {}
					if not self.noCompletedEvent then
						events[#events + 1] = { "AUCTION_HOUSE_PURCHASE_COMPLETED", auctionID }
					end
					if self.wonNotice then
						local won = sim.G.Enum.AuctionHouseNotification.AuctionWon
						events[#events + 1] = { "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION", won, item.name, auctionID }
					end
					return bought(unpack(events))
				end
			end
		end
		refuse(errors.ItemNotFound)
	end)
	api("StartCommoditiesPurchase", function(itemID, quantity)
		local c = self.commodities[itemID]
		local total, left = 0, quantity
		for _, t in ipairs(c and c.tiers or {}) do
			local take = math.min(left, t.quantity - (t.own or 0))
			total = total + take * t.unitPrice
			left = left - take
		end
		if not c or left > 0 then
			self:after(function()
				self:fire("COMMODITY_PRICE_UNAVAILABLE")
			end)
			return
		end
		self.quote = { itemID = itemID, quantity = quantity, total = total, at = sim.time }
		self:after(function()
			self:fire("COMMODITY_PRICE_UPDATED", math.ceil(total / quantity), total)
		end)
	end)
	api("ConfirmCommoditiesPurchase", function(itemID, quantity)
		local q = self.quote
		self.quote = nil
		if q and q.spoiled then
			self:after(function()
				self:fire("AUCTION_HOUSE_SHOW_ERROR", 10)
			end)
			return
		end
		if not q or q.itemID ~= itemID or q.quantity ~= quantity or q.total > self.money then
			self:after(function()
				self:fire("COMMODITY_PURCHASE_FAILED")
			end)
			return
		end
		local left = quantity
		for _, t in ipairs(self.commodities[itemID].tiers) do
			local take = math.min(left, t.quantity - (t.own or 0))
			t.quantity = t.quantity - take
			left = left - take
		end
		self.money = self.money - q.total
		self.mail[#self.mail + 1] = { itemID = itemID, count = quantity }
		bought({ "COMMODITY_PURCHASE_SUCCEEDED" })
	end)
	api("CancelCommoditiesPurchase", function()
		self.quote = nil
	end)
	api("GetQuoteDurationRemaining", function()
		if not self.quote then
			return 0
		end
		return math.max(0, 30 - (sim.time - self.quote.at))
	end)

	-- The bags, and what the auction house takes from them.
	local function slotOf(location)
		if type(location) ~= "table" or not location.GetBagAndSlot then
			return nil
		end
		local bag, slot = location:GetBagAndSlot()
		return self.bags[bag] and self.bags[bag][slot]
	end
	local function countIn(bag, itemID)
		local n = 0
		for _, b in pairs(self.bags[bag] or {}) do
			if b.itemID == itemID then
				n = n + b.count
			end
		end
		return n
	end
	local function carried(itemID)
		return countIn(0, itemID) + countIn(5, itemID)
	end
	impl["C_Item.GetItemCount"] = function(item, includeBank)
		local itemID = idOf(item)
		return carried(itemID) + (includeBank and self.bankCounted and countIn(6, itemID) or 0)
	end
	sim.G.GetInboxNumItems = function()
		return math.min(#self.mail, self.mailShown), #self.mail
	end
	sim.G.GetInboxItem = function(index, attachment)
		local mail = attachment == 1 and index <= self.mailShown and self.mail[index]
		if mail then
			return self.info[mail.itemID].name, mail.itemID, 134400, mail.count
		end
	end
	sim.G.ATTACHMENTS_MAX_RECEIVE = 16

	-- Tailoring, and Blizzard's own list of tracked recipes.
	if spec.recipes then
		local recipes = {}
		for i, r in ipairs(spec.recipes) do
			recipes[i] = { id = r.id, name = r.name, category = 1, itemID = r.makes, reagents = r.reagents }
		end
		sim.world.professions = {
			{
				skillLineID = 197,
				name = "Tailoring",
				skill = 300,
				max = 300,
				categories = { { id = 1, name = "Cloth" } },
				recipes = recipes,
			},
		}
		-- Every slot has this list, empty for one of a fixed amount; the sim's schematics leave it out.
		local schematicOf = impl["C_TradeSkillUI.GetRecipeSchematic"]
		impl["C_TradeSkillUI.GetRecipeSchematic"] = function(recipeID, isRecraft)
			local schematic = schematicOf(recipeID, isRecraft)
			for _, slot in ipairs(schematic and schematic.reagentSlotSchematics or {}) do
				slot.variableQuantities = {}
			end
			return schematic
		end
	end
	self.tracked = {}
	for i, recipeID in ipairs(spec.tracked or {}) do
		self.tracked[i] = recipeID
	end
	local function trackedAt(recipeID)
		for i, id in ipairs(self.tracked) do
			if id == recipeID then
				return i
			end
		end
	end
	impl["C_TradeSkillUI.GetRecipesTracked"] = function(isRecraft)
		return isRecraft and {} or { unpack(self.tracked) }
	end
	impl["C_TradeSkillUI.IsRecipeTracked"] = function(recipeID, isRecraft)
		return not isRecraft and trackedAt(recipeID) ~= nil
	end
	impl["C_TradeSkillUI.SetRecipeTracked"] = function(recipeID, tracked)
		local at = trackedAt(recipeID)
		if tracked and not at then
			self.tracked[#self.tracked + 1] = recipeID
		elseif not tracked and at then
			table.remove(self.tracked, at)
		end
		self:fire("TRACKED_RECIPE_UPDATE", recipeID, tracked)
	end
	impl["C_TradeSkillUI.GetRecipeLink"] = function(recipeID)
		for _, r in ipairs(spec.recipes or {}) do
			if r.id == recipeID then
				return string.format("|cffffd000|Henchant:%d|h[%s]|h|r", recipeID, r.name)
			end
		end
	end
	impl["C_Container.GetContainerNumSlots"] = function(bag)
		return self.bags[bag] and 16 or 0
	end
	impl["C_Container.GetContainerItemInfo"] = function(bag, slot)
		local b = self.bags[bag] and self.bags[bag][slot]
		if not b then
			return nil
		end
		return {
			iconFileID = 134400,
			stackCount = b.count,
			isLocked = false,
			quality = b.quality or 2,
			isReadable = false,
			hasLoot = false,
			hyperlink = itemLink(b.itemID),
			isFiltered = false,
			hasNoValue = false,
			itemID = b.itemID,
			isBound = b.bound == true,
		}
	end
	-- What GameTooltip:SetBagItem shows: the item's name line, which tooltip post calls then add to.
	impl["C_TooltipInfo.GetBagItem"] = function(bag, slot)
		local b = self.bags[bag] and self.bags[bag][slot]
		if not b then
			return nil
		end
		local Enum = sim.G.Enum
		return {
			type = Enum.TooltipDataType.Item,
			id = b.itemID,
			lines = { { type = Enum.TooltipDataLineType.ItemName, leftText = self.info[b.itemID].name } },
		}
	end
	impl["C_Item.DoesItemExist"] = function(location)
		return slotOf(location) ~= nil
	end
	impl["C_Item.GetItemID"] = function(location)
		local b = slotOf(location)
		return b and b.itemID
	end
	impl["C_Item.GetStackCount"] = function(location)
		local b = slotOf(location)
		return b and b.count or 0
	end
	api("IsSellItemValid", function(location)
		local b = slotOf(location)
		return b ~= nil and not b.bound
	end)
	api("GetItemCommodityStatus", function(location)
		local b = slotOf(location)
		local status = sim.G.Enum.ItemCommodityStatus
		if not b then
			return status.Unknown
		end
		return self.info[b.itemID].isCommodity and status.Commodity or status.Item
	end)
	api("GetItemKeyFromItem", function(location)
		local b = slotOf(location)
		local item = b and self.items[keyOf({ itemID = b.itemID })]
		return {
			itemID = b.itemID,
			itemLevel = item and item.itemKey.itemLevel or 0,
			itemSuffix = 0,
			battlePetSpeciesID = 0,
		}
	end)
	-- Every copy: one item ID is one item in the fake, and Blizzard's sell frame offers the same count for items.
	api("GetAvailablePostCount", function(location)
		local b = slotOf(location)
		if not b then
			return 0
		end
		return carried(b.itemID)
	end)
	api("CalculateCommodityDeposit", function(itemID, duration, quantity)
		return 10 * duration * quantity
	end)
	api("CalculateItemDeposit", function(location, duration, quantity)
		return 50 * duration * quantity
	end)

	-- An auction the server creates: out of the bags, onto the auction house as your own. `quiet` sends no
	-- AUCTION_HOUSE_AUCTION_CREATED.
	local function create(itemID, quantity, unitPrice, deposit, quiet)
		local left = quantity
		for _, bag in pairs(self.bags) do
			for slot = 16, 1, -1 do
				local b = bag[slot]
				if b and b.itemID == itemID and left > 0 then
					local take = math.min(left, b.count)
					b.count = b.count - take
					left = left - take
					if b.count == 0 then
						bag[slot] = nil
					end
				end
			end
		end
		self.money = self.money - deposit
		self.nextAuctionID = self.nextAuctionID + 1
		local info = self.info[itemID]
		if info.isCommodity then
			local c = self.commodities[itemID]
			if not c then
				c = { itemID = itemID, name = info.name, tiers = {} }
				c.itemKey = { itemID = itemID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
				self.commodities[itemID] = c
			end
			c.tiers[#c.tiers + 1] = { unitPrice = unitPrice, quantity = quantity, own = quantity }
			table.sort(c.tiers, function(a, b)
				return a.unitPrice < b.unitPrice
			end)
		else
			local key = keyOf({ itemID = itemID })
			local item = self.items[key]
			if not item then
				item = { itemID = itemID, name = info.name, auctions = {} }
				item.itemKey = { itemID = itemID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
				self.items[key] = item
			end
			item.auctions[#item.auctions + 1] = { id = self.nextAuctionID, buyout = unitPrice, own = true }
		end
		if not quiet then
			self:fire("AUCTION_HOUSE_AUCTION_CREATED", self.nextAuctionID)
		end
		self:fire("BAG_UPDATE_DELAYED")
		self:fire("PLAYER_MONEY")
	end
	-- Several copies of an item go up as an auction each, one after another, with Blizzard's multisell events.
	-- spec.multisell picks what the server sends: "events" (default) the created event and the multisell count for
	-- each, "created" only the created events, "once" one created event after the last and nothing else.
	-- spec.multisellStop: how many go up before AUCTION_MULTISELL_FAILURE.
	local function multisell(itemID, quantity, unitPrice, deposit)
		local mode = self.multisell or "events"
		local stop = self.multisellStop
		if mode == "events" then
			self:after(function()
				self:fire("AUCTION_MULTISELL_START", quantity)
			end)
		end
		for i = 1, quantity do
			self:after(function()
				if stop and i > stop then
					if i == stop + 1 and mode == "events" then
						self:fire("AUCTION_MULTISELL_FAILURE")
					end
					return
				end
				create(itemID, 1, unitPrice, deposit / quantity, mode == "once" and i < quantity)
				if mode == "events" then
					self:fire("AUCTION_MULTISELL_UPDATE", i, quantity)
				end
			end, self.latency * (i + 1))
		end
	end
	local function accept(itemID, quantity, unitPrice, deposit)
		if quantity > 1 and not self.info[itemID].isCommodity then
			multisell(itemID, quantity, unitPrice, deposit)
			return
		end
		self:after(function()
			create(itemID, quantity, unitPrice, deposit)
		end)
	end
	local function post(confirming, location, duration, quantity, unitPrice)
		local b = slotOf(location)
		if not b or quantity > carried(b.itemID) then
			return refuse(errors.ItemNotFound)
		end
		if self.postError then
			self:after(function()
				self:fire("AUCTION_HOUSE_POST_ERROR")
			end)
			return false
		end
		if self.postRefuse then
			refuse(self.postRefuse)
			return false
		end
		if self.postWarning and not confirming then
			self:after(function()
				self:fire("AUCTION_HOUSE_POST_WARNING")
			end)
			return true
		end
		local deposit = (self.info[b.itemID].isCommodity and 10 or 50) * duration * quantity
		accept(b.itemID, quantity, unitPrice, deposit)
		return false
	end
	api("PostCommodity", function(location, duration, quantity, unitPrice)
		return post(false, location, duration, quantity, unitPrice)
	end)
	api("ConfirmPostCommodity", function(location, duration, quantity, unitPrice)
		return post(true, location, duration, quantity, unitPrice)
	end)
	api("PostItem", function(location, duration, quantity, _, buyout)
		return post(false, location, duration, quantity, buyout)
	end)
	api("ConfirmPostItem", function(location, duration, quantity, _, buyout)
		return post(true, location, duration, quantity, buyout)
	end)
	return self
end

-- Opens the mailbox and reads it, as the client does; `take` moves what the inbox shows into the bags.
function Fake:openMail(take)
	self:fire("MAIL_SHOW")
	self:fire("MAIL_INBOX_UPDATE")
	self:tick(0.3)
	if take then
		for _ = 1, math.min(#self.mail, self.mailShown) do
			local mail = table.remove(self.mail, 1)
			self:give(mail.itemID, mail.count)
			self:fire("MAIL_INBOX_UPDATE")
		end
		self:fire("BAG_UPDATE_DELAYED")
		self:tick(0.3)
	end
	self:fire("MAIL_CLOSED")
	self:tick(0.1)
end

-- Puts items in the bags without a word to the client.
function Fake:give(itemID, count)
	for slot = 1, 16 do
		if not self.bags[0][slot] then
			self.bags[0][slot] = { itemID = itemID, count = count }
			return
		end
	end
end

function Fake:openBank()
	self.bankCounted = true
	self:fire("BANKFRAME_OPENED")
	self:tick(0.6)
	self:fire("BANKFRAME_CLOSED")
end

function Fake:sortedAuctions(item)
	local list = {}
	for _, a in ipairs(item.auctions) do
		list[#list + 1] = a
	end
	table.sort(list, function(a, b)
		return (a.buyout or math.huge) < (b.buyout or math.huge)
	end)
	return list
end

function Fake:browseResults()
	local out = {}
	for _, item in pairs(self.items) do
		local minPrice, own, total = nil, false, 0
		for _, a in ipairs(item.auctions) do
			total = total + (a.quantity or 1)
			own = own or a.own == true
			local price = a.buyout or a.bid
			if price and (not minPrice or price < minPrice) then
				minPrice = price
			end
		end
		out[#out + 1] =
			{ itemKey = item.itemKey, totalQuantity = total, minPrice = minPrice or 0, containsOwnerItem = own }
	end
	for _, c in pairs(self.commodities) do
		local minPrice, total = nil, 0
		for _, t in ipairs(c.tiers) do
			total = total + t.quantity
			if t.quantity > 0 and (not minPrice or t.unitPrice < minPrice) then
				minPrice = t.unitPrice
			end
		end
		out[#out + 1] =
			{ itemKey = c.itemKey, totalQuantity = total, minPrice = minPrice or 0, containsOwnerItem = false }
	end
	table.sort(out, function(a, b)
		return a.itemKey.itemID < b.itemKey.itemID
	end)
	return out
end

function Fake:after(f, delay)
	self.queue[#self.queue + 1] = { due = self.sim.time + (delay or self.latency), f = f }
end

function Fake:fire(event, ...)
	self.sim.events.fire(event, ...)
end

-- Advances the client and delivers server answers as they fall due.
function Fake:tick(seconds)
	local remaining = seconds or 0.05
	repeat
		local d = math.min(0.05, remaining)
		remaining = remaining - d
		self.sim:advance(d)
		local due, keep = {}, {}
		for _, item in ipairs(self.queue) do
			if item.due <= self.sim.time + 1e-9 then
				due[#due + 1] = item
			else
				keep[#keep + 1] = item
			end
		end
		self.queue = keep
		for _, item in ipairs(due) do
			item.f()
		end
		self.sim.events.flush()
	until remaining <= 1e-9
end

function Fake:count(name)
	local n = 0
	for _, call in ipairs(self.calls) do
		if call.name == name then
			n = n + 1
		end
	end
	return n
end

-- Calls of that name the addon made itself (Blizzard's own code runs untainted).
function Fake:countOurs(name)
	local n = 0
	for _, call in ipairs(self.calls) do
		if call.name == name and call.taint == "GoingOnce" then
			n = n + 1
		end
	end
	return n
end

function Fake:last(name)
	for i = #self.calls, 1, -1 do
		if self.calls[i].name == name then
			return self.calls[i]
		end
	end
end

return Fake
