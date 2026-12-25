-- Going Once: a Buyout button on every row of the auction house's browse list (WoW: Forever). This file holds the
-- Buy column, the reads it shares with the Post list (Sell.lua) and the Shopping list (Shopping.lua), and the
-- settings; Prices.lua keeps the prices every scan and read finds, Tooltip.lua shows them on items, Recipes.lua works
-- out what your tracked recipes need.
--
-- Forever runs the modern auction house. A browse row only carries the item and its lowest price, and buying
-- gear needs an auction ID that only an item search returns; the server also only takes a bid on an auction
-- from the last item search sent (seen in game by auxForever). So hovering a row reads its auctions and the
-- click buys the cheapest. PlaceBid and StartCommoditiesPurchase must come from a click; trade goods also
-- need the server's quote before ConfirmCommoditiesPurchase, which does not.
--
-- A search sent while a trade good's quote is open spoils it ("Internal auction error", seen by auxForever), so
-- reads wait while a purchase is in flight.
--
-- An auction house error names no request, and Forever's server answers a buyout whose price has copper in it with
-- "Internal auction error" at once and still sells the item 2 to 3 seconds later: all 4 such buyouts logged in
-- game and none of the 12 at a whole silver price (2026-11-15 to 18, nothing else sent in between). So a purchase
-- ends on its own answer, and on an error only when that error can only be a bid's. Blizzard's frame does not get
-- to flash the error such a price is known to draw (MuteErrors).
--
-- The buttons have a column of their own at the right. Blizzard sizes the browse table to the list's scroll box,
-- so making that box a column narrower frees the space without touching Blizzard's table; rows are followed with
-- hooksecurefunc hooks, so Blizzard's auction house code keeps running untainted. The one exception is putting
-- the scroll position back (KeepScroll).
--
-- Every item search makes the server refresh the browse results, and Blizzard answers a refresh by drawing the
-- whole list again from the top: three times over when it was scrolled, with the scroll put back (57 rows for one
-- read in the tests). A sweep down the list sent 40 searches in 23 seconds in game (2026-11-18), which stuttered.
-- So a row is read only once the mouse rests on it (Rest), and Blizzard's list does not hear the refresh a hover
-- read causes (Mute).

local ADDON, ns = ...

-- How long the mouse rests on a row, or on its Buy button, before the row is read. Moving on, or the list
-- scrolling, starts the wait again.
local REST_ROW = 0.15
local REST_BUTTON = 0.04
-- How far the mouse may drift and still be resting, in UI units.
local REST_SLOP = 3
local SCROLL_SETTLE = 0.25
-- How long Blizzard's list stays deaf to refreshes after a hover read goes out, and after each answer to it. The
-- server answered a search twice in game, the second time up to 0.58 s after the first (2026-11-18).
local MUTE_SECONDS = 2
local MUTE_TAIL = 1
-- A refresh this soon after one of this addon's reads may be that read's.
local REFRESH_WINDOW = 1.5
-- A browse search counts as answered this long after it went out, when its answer could not be told from a read's
-- refresh.
local BROWSE_SETTLE = 3
local OFFER_SECONDS = 30
local ANSWER_TIMEOUT = 4
-- The client may not fire the results event again for results it already holds (auxForever).
local CACHED_ANSWER_DELAY = 1
local CONFIRM_SECONDS = 8
local BOUGHT_SECONDS = 0.8
local PURCHASE_TIMEOUT = 10
-- How long a purchase still waits for its own answer after an error that may not end it. Bids were answered 2 to 3
-- seconds after they went out in game.
local ERROR_GRACE = 5
-- A purchase given up on is still reported if its answer comes within this.
local LATE_SECONDS = 60
local BUTTON_WIDTH, BUTTON_HEIGHT = 70, 18
local COLUMN_WIDTH = BUTTON_WIDTH + 8
-- Blizzard's column headers overlap by this much (AuctionHouseTableBuilder.GetBrowseListLayout).
local HEADER_OVERLAP = 2
local LABEL_MARGIN = 12
local LOG_SIZE = 200
-- How many of the cheapest listings a read keeps to show.
local LISTINGS = 8
-- A few cheap listings under a jump in price: at most THIN_SHARE of all listed, under a price at least JUMP times the
-- one below it. The next buyer takes them anyway, so a post need not go as low (db.postAboveFew).
local THIN_SHARE = 0.25
local JUMP = 1.25
-- How long after one of this addon's reads a scan sends no page: a click to buy or post what it priced may follow.
local READ_HOLD = 3

local DEFAULTS = {
	confirmAbove = 50 * 10000,
	autoConfirm = true,
	announce = true,
	scanOnOpen = true,
	tooltipPrices = true,
	sellList = true,
	postAboveFew = true,
	hideJunk = true,
	-- Extras not everyone wants, so off by default: until one is turned on, nothing of it listens or shows.
	shoppingList = false,
	craftCost = false,
}

local db
local sorts
local setUp = false
-- Blizzard's browse results frame and its list of rows.
local browse
local browseList
-- The Buy column: a strip right of Blizzard's scroll box, which clips the buttons where the list scrolls.
local column
local settingsCategory

-- Offers are what a read found: the cheapest gear auction, or a trade good's price tiers.
local offers = {}
local commodityOffers = {}
-- Whether an item key is a trade good, once the client has said: rows come and go as the list scrolls.
local kinds = {}
-- Key of the last item or trade good search anyone sent; purchases go through it.
local lastSearch
local queued
-- The slot under the mouse, and the wait for the mouse to rest on it: since when, where, and for how long.
local hovered
local restSince, restX, restY, restFor = 0, 0, 0, 0
-- A frame whose OnUpdate watches the mouse; shown only while a hover waits.
local pointer
-- Whether Blizzard's browse frame is deaf to browse refreshes, and until when.
local muted = false
local muteUntil = 0
local muteTimer = false
-- Set while this addon sends its own read, so the search hook can tell it from anyone else's.
local sending = false
local ownSearchAt = -math.huge
-- Until when Blizzard's list must hear the next refresh: a browse search's answer may still be on its way, or
-- the refresh after a purchase. nil when nothing is awaited.
local listenUntil
-- The one purchase in flight: { kind = "item" | "commodity", state = "quoting" | "quoted" | "buying", ... }.
local purchase
-- Whether Blizzard's auction house frame is kept from hearing errors (MuteErrors).
local errorsMuted = false
-- The last purchase given up on while buying, until LATE_SECONDS: its answer may still come.
local late
-- Gear waiting for a second click: { key, auctionID, untilTime }.
local confirming
local bought = {}
-- Gear bought several at a time: how many are still to buy, by item key. Each takes a click of its own: PlaceBid
-- takes one auction, and Forever blocks a second one from the same click (ADDON_ACTION_BLOCKED, seen in game
-- 2026-12-08).
local batches = {}
-- The restricted auction call this addon is making, if any. Forever reports a refused one inside the call and names
-- it "UNKNOWN()" (2026-12-08), so ADDON_ACTION_BLOCKED goes by this instead.
local calling
-- Set when a new browse search starts, so its results may scroll the list to the top.
local freshBrowse = false
-- How far down the list is scrolled (0 to 1), what that was before the frame at scrollAt, and when it last moved.
local scrollPercent, scrollBefore, scrollAt = 0, 0, -1
local scrolledAt = -math.huge
local amountBox

-- One per row of Blizzard's browse list: its Buy button in the column, and the row's data.
local Slot = {}
Slot.__index = Slot
local slots = setmetatable({}, { __mode = "k" })

local Read, Refresh, RefreshKey, RefreshAll

local function Now()
	return GetTime()
end

-- Whether `seconds` have gone by since `since`. Frame times are sums of floats, so a hair short still counts.
local function Passed(since, seconds)
	return GetTime() - since >= seconds - 0.001
end

local function KeyOf(itemKey)
	return string.format(
		"%d:%d:%d:%d",
		itemKey.itemID,
		itemKey.itemLevel or 0,
		itemKey.itemSuffix or 0,
		itemKey.battlePetSpeciesID or 0
	)
end

local function CopyKey(itemKey)
	return {
		itemID = itemKey.itemID,
		itemLevel = itemKey.itemLevel or 0,
		itemSuffix = itemKey.itemSuffix or 0,
		battlePetSpeciesID = itemKey.battlePetSpeciesID or 0,
	}
end

local function Money(amount)
	return GetMoneyString(amount, true)
end

local function Green(text)
	return GREEN_FONT_COLOR:WrapTextInColorCode(text)
end

local function Orange(text)
	return ORANGE_FONT_COLOR:WrapTextInColorCode(text)
end

local function Red(text)
	return RED_FONT_COLOR:WrapTextInColorCode(text)
end

local function Print(text)
	DEFAULT_CHAT_FRAME:AddMessage(NORMAL_FONT_COLOR:WrapTextInColorCode("Going Once: ") .. text)
end

-- What the addon asked for and what the auction house answered, kept in the saved variables so a purchase
-- that went wrong can be read back after a /reload.
local function Log(...)
	if not db then
		return
	end
	local parts = { date("%H:%M:%S"), string.format("%.2f", GetTime()) }
	for i = 1, select("#", ...) do
		parts[#parts + 1] = tostring((select(i, ...)))
	end
	local log = db.log
	log[#log + 1] = table.concat(parts, " ")
	while #log > LOG_SIZE do
		table.remove(log, 1)
	end
end

local function Amount(itemID)
	return db.amounts[itemID] or 1
end

local function Expensive(amount)
	return db.confirmAbove > 0 and amount >= db.confirmAbove
end

local function ItemText(itemKey, link)
	if link then
		return link
	end
	local _, itemLink = C_Item.GetItemInfo(itemKey.itemID)
	if itemLink then
		return itemLink
	end
	local info = C_AuctionHouse.GetItemKeyInfo(itemKey)
	return info and info.itemName or ("item " .. itemKey.itemID)
end

local function ErrorText(code)
	local text = AuctionHouseUtil and AuctionHouseUtil.GetErrorText and AuctionHouseUtil.GetErrorText(code)
	return (text and text ~= "") and text or ("error " .. tostring(code))
end

---------------------------------------------------------------------------------------------------------------
-- Offers
---------------------------------------------------------------------------------------------------------------

local function Offer(itemKey, commodity)
	local key = KeyOf(itemKey)
	local offer = offers[key]
	if not offer then
		offer = { key = key, itemKey = CopyKey(itemKey) }
		offers[key] = offer
	end
	if commodity ~= nil and offer.commodity ~= commodity then
		offer.commodity = commodity
		if commodity then
			commodityOffers[itemKey.itemID] = offer
		end
	end
	return offer
end

local function Waiting(offer)
	return offer.state == "loading" and Now() - offer.sentAt < ANSWER_TIMEOUT
end

-- An answer still worth showing: recent, and from the last search sent. Gear can only be bid on from that
-- search, and a trade good's quote from an older read failed for auxForever.
local function Known(offer)
	if offer.state ~= "ready" and offer.state ~= "none" then
		return false
	end
	if Now() - offer.readyAt >= OFFER_SECONDS then
		return false
	end
	return lastSearch == offer.key
end

local function Usable(offer)
	return Known(offer) and offer.state == "ready" and (offer.commodity or offer.auctionID ~= nil)
end

-- An answer still worth pricing a post from. Unlike a bid, a price does not need the item's search to be the last.
local function Fresh(offer)
	return offer ~= nil and (offer.state == "ready" or offer.state == "none") and Now() - offer.readyAt < OFFER_SECONDS
end

-- A purchase or post in flight, or a scan's first answer on its way (a read's browse refresh could pass for it):
-- reads wait for it, so its answers are not mixed with theirs. The rest of a scan waits for the player instead
-- (ns.PlayerBusy).
local function Busy()
	return purchase ~= nil or ns.posting ~= nil or ns.ScanStarting()
end

local function Forget(offer)
	offer.state = nil
	offer.auctionID = nil
	offer.price = nil
end

-- Reads go out only from the visible browse list or Post list, and never while a quote is open: Blizzard's buy dialog
-- holds one whenever it shows.
local function ListReady()
	if not (browseList and browseList:IsVisible()) and not ns.SellShown() then
		return false
	end
	local dialog = AuctionHouseFrame.BuyDialog
	return not (dialog and dialog:IsShown())
end

---------------------------------------------------------------------------------------------------------------
-- Mute: Blizzard's list does not hear the refresh a hover read causes
---------------------------------------------------------------------------------------------------------------

-- The refresh carries nothing a hover needs: the button and its tooltip show what the read found. Blizzard's frame
-- registers for the event once, on load, so taking it off and putting it back is an engine call that leaves
-- Blizzard's Lua alone. A refresh that is not heard is not made up for: the row keeps the price it had, as it does
-- without this addon, until the next search or purchase.
local REFRESH_EVENT = "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED"

local function Unmute()
	muteUntil = 0
	if muted then
		muted = false
		browse:RegisterEvent(REFRESH_EVENT)
	end
end

local function MuteRunsOut()
	muteTimer = false
	if not muted then
		return
	end
	local left = muteUntil - Now()
	if left > 0.001 then
		muteTimer = true
		C_Timer.After(left, MuteRunsOut)
	else
		Unmute()
	end
end

local function Mute(seconds)
	muteUntil = math.max(muteUntil, Now() + seconds)
	if not muted then
		muted = true
		browse:UnregisterEvent(REFRESH_EVENT)
	end
	if not muteTimer then
		muteTimer = true
		C_Timer.After(seconds, MuteRunsOut)
	end
end

-- Whether Blizzard's list is still owed a refresh (see listenUntil), so a hover read may not mute it.
local function Listening()
	if listenUntil and Now() >= listenUntil then
		listenUntil = nil
	end
	return listenUntil ~= nil
end

-- Blizzard's auction house frame flashes every error in red, and it registers for the event each time it is
-- shown, so this is the same kind of engine call as Mute. While a bid at a price with copper is out, the errors
-- that come are flashed from here instead (FlashError), all but the one such a price always draws.
local ERROR_EVENT = "AUCTION_HOUSE_SHOW_ERROR"
local COPPER_ERROR = Enum.AuctionHouseError.DatabaseError

local function MuteErrors()
	if not errorsMuted then
		errorsMuted = true
		AuctionHouseFrame:UnregisterEvent(ERROR_EVENT)
	end
end

local function UnmuteErrors()
	if not errorsMuted or (purchase and purchase.quiet) then
		return
	end
	errorsMuted = false
	-- Hidden, the frame listens for nothing.
	if AuctionHouseFrame:IsShown() then
		AuctionHouseFrame:RegisterEvent(ERROR_EVENT)
	end
end

local function FlashError(code)
	local r, g, b = RED_FONT_COLOR:GetRGB()
	UIErrorsFrame:AddMessage(ErrorText(code), r, g, b, 1)
end

-- refresh: lets Blizzard's list hear this read's refresh, so the row shows what is left after a purchase.
local function Send(offer, refresh)
	if queued and queued ~= offer and queued.state == "loading" then
		Forget(queued)
		Refresh(queued)
	end
	offer.state = "loading"
	offer.sentAt = Now()
	offer.askedMore = nil
	offer.refresh = refresh or nil
	if Busy() then
		queued = offer
		Log("hold", offer.key)
		Refresh(offer)
		return
	end
	if not ListReady() then
		queued = nil
		Forget(offer)
		Refresh(offer)
		return
	end
	if not C_AuctionHouse.IsThrottledMessageSystemReady() then
		queued = offer
		Log("throttled", offer.key)
		Refresh(offer)
		return
	end
	queued = nil
	-- A trade good can have an offer under two keys (a browse row's and the Shopping list's). Its answer names only the
	-- item, so it goes to the one asked about last.
	if offer.commodity then
		commodityOffers[offer.itemKey.itemID] = offer
	end
	local sentAt = offer.sentAt
	if offer.refresh then
		listenUntil = math.max(listenUntil or 0, sentAt + REFRESH_WINDOW)
	end
	if Listening() then
		Unmute()
	else
		Mute(MUTE_SECONDS)
	end
	ownSearchAt = sentAt
	sending = true
	C_AuctionHouse.SendSearchQuery(offer.itemKey, sorts, true)
	sending = false
	C_Timer.After(CACHED_ANSWER_DELAY, function()
		if offer.state == "loading" and offer.sentAt == sentAt and C_AuctionHouse.HasSearchResults(offer.itemKey) then
			Read(offer)
		end
	end)
	C_Timer.After(ANSWER_TIMEOUT, function()
		if offer.state == "loading" and offer.sentAt == sentAt then
			Refresh(offer)
		end
	end)
	Refresh(offer)
end

-- A read held back by a purchase, a post or a scan's first answer goes out once none is left.
function ns.ReleaseQueued()
	local waiting = queued
	if waiting and waiting.state == "loading" and not Busy() then
		queued = nil
		Send(waiting, waiting.refresh)
	end
end

-- The few cheap listings under the first jump in price, if they are few enough: { price = the price above the
-- jump, count = how many are under it }. `listings` is sorted cheapest first.
local function ThinBottom(listings)
	local total = 0
	for _, listing in ipairs(listings) do
		total = total + listing.quantity
	end
	local below = 0
	for i = 2, #listings do
		below = below + listings[i - 1].quantity
		if below > total * THIN_SHARE then
			return nil
		end
		if listings[i].price >= listings[i - 1].price * JUMP then
			return { price = listings[i].price, count = below }
		end
	end
end

-- A read's listings, cheapest first: whether a few cheap ones sit under a jump in price, and the cheapest LISTINGS
-- for the Post list's tooltips.
local function KeepListings(offer, listings)
	table.sort(listings, function(a, b)
		return a.price < b.price
	end)
	offer.thin = ThinBottom(listings)
	for i = #listings, LISTINGS + 1, -1 do
		listings[i] = nil
	end
	offer.listings = listings
end

local function ReadItem(offer)
	local itemKey = offer.itemKey
	-- lowest: the cheapest buyout of one, your own included, for posts and the prices kept. A row can hold several
	-- auctions at one price (its quantity), and its buyout is one item's: Blizzard's sell frame prices a post from
	-- it per item, and its Buyout button bids exactly that for one.
	local best, own, bidsOnly, lowest, listed, listings = nil, nil, nil, nil, 0, {}
	for i = 1, C_AuctionHouse.GetNumItemSearchResults(itemKey) do
		local result = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
		if result then
			local quantity = math.max(result.quantity or 1, 1)
			local mine = result.containsOwnerItem or result.containsAccountItem
			local buyout = result.buyoutAmount
			listed = listed + quantity
			if buyout and buyout > 0 then
				if not lowest or buyout < lowest then
					lowest = buyout
				end
				listings[#listings + 1] = { price = buyout, quantity = quantity, own = mine or nil }
			end
			if mine then
				own = true
			elseif not buyout or buyout == 0 then
				bidsOnly = true
			elseif not best or buyout < best.buyoutAmount then
				best = result
			end
		end
	end
	if not best and not offer.askedMore and not purchase and not C_AuctionHouse.HasFullItemSearchResults(itemKey) then
		offer.askedMore = true
		C_AuctionHouse.RequestMoreItemSearchResults(itemKey)
		return
	end
	offer.readyAt = Now()
	offer.lowest = lowest
	offer.listed = listed
	KeepListings(offer, listings)
	if best then
		offer.state = "ready"
		offer.auctionID = best.auctionID
		offer.price = best.buyoutAmount
		offer.link = best.itemLink
		offer.reason = nil
		Log("read", offer.key, "auction", best.auctionID, "buyout", best.buyoutAmount)
	else
		offer.state = "none"
		offer.auctionID = nil
		offer.price = nil
		offer.reason = own and "own" or bidsOnly and "bids" or "gone"
		Log("read", offer.key, "none", offer.reason)
	end
	ns.RecordRead(offer)
	Refresh(offer)
end

local function ReadCommodity(offer)
	local itemID = offer.itemKey.itemID
	local tiers, available, own, lowest, listed, listings = {}, 0, false, nil, 0, {}
	for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(itemID) do
		local result = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
		if result then
			listed = listed + result.quantity
			if result.quantity > 0 then
				if not lowest or result.unitPrice < lowest then
					lowest = result.unitPrice
				end
				local mine = result.numOwnerItems or 0
				listings[#listings + 1] =
					{ price = result.unitPrice, quantity = result.quantity, own = mine > 0 and mine or nil }
			end
			-- The game skips your own units when it sells, cheapest first.
			local quantity = result.quantity - (result.numOwnerItems or 0)
			if quantity > 0 then
				tiers[#tiers + 1] = { unitPrice = result.unitPrice, quantity = quantity }
				available = available + quantity
			end
			own = own or result.containsOwnerItem
		end
	end
	offer.tiers = tiers
	offer.available = available
	offer.lowest = lowest
	offer.listed = listed
	KeepListings(offer, listings)
	offer.full = C_AuctionHouse.HasFullCommoditySearchResults(itemID)
	offer.readyAt = Now()
	if available > 0 or not offer.full then
		offer.state = "ready"
		offer.reason = nil
	else
		offer.state = "none"
		offer.reason = own and "own" or "gone"
	end
	Log("read", offer.key, "tiers", #tiers, "cheapest", tiers[1] and tiers[1].unitPrice, "available", available)
	if offer.full then
		ns.RecordRead(offer)
	end
	Refresh(offer)
end

function Read(offer)
	-- The refresh may come with the answer or after it.
	if muted then
		Mute(MUTE_TAIL)
	end
	if offer.commodity then
		ReadCommodity(offer)
	else
		ReadItem(offer)
	end
end

-- Total for the cheapest `quantity` units read so far, and whether the read held that many.
local function Estimate(offer, quantity)
	local total, left = 0, quantity
	for _, tier in ipairs(offer.tiers or {}) do
		local take = math.min(left, tier.quantity)
		total = total + take * tier.unitPrice
		left = left - take
		if left == 0 then
			return total, true
		end
	end
	return total, false
end

---------------------------------------------------------------------------------------------------------------
-- Hover
---------------------------------------------------------------------------------------------------------------

-- refresh: see Send.
local function Want(slot, refresh)
	local row = slot.rowData
	if not row or row.totalQuantity == 0 or slot.need == 0 then
		return
	end
	local commodity = slot:Commodity()
	if commodity == nil then
		return
	end
	local offer = Offer(row.itemKey, commodity)
	if Waiting(offer) or Known(offer) then
		return
	end
	if purchase and purchase.key == offer.key then
		return
	end
	Send(offer, refresh)
end

-- The mouse came onto the slot: its row is read once the mouse has rested there for `seconds`.
local function Rest(slot, seconds)
	hovered = slot
	restFor = seconds
	restSince = Now()
	restX, restY = GetCursorPosition()
	pointer:Show()
end

-- Runs every frame, but only while a hover waits for the mouse to rest.
local function WatchPointer()
	local slot = hovered
	if not slot or not slot.rowData or not slot.button:IsVisible() then
		pointer:Hide()
		return
	end
	local x, y = GetCursorPosition()
	local slop = REST_SLOP * pointer:GetEffectiveScale()
	if math.abs(x - restX) > slop or math.abs(y - restY) > slop then
		restX, restY, restSince = x, y, Now()
	elseif Passed(restSince, restFor) and Passed(scrolledAt, SCROLL_SETTLE) then
		pointer:Hide()
		Want(slot)
	end
end

local function Unhover(slot)
	if hovered ~= slot then
		return
	end
	hovered = nil
	pointer:Hide()
	-- A read that was held back and never sent is not worth sending for a row the mouse has left.
	local offer = queued
	if offer and offer.key == slot.key and offer.state == "loading" then
		queued = nil
		Forget(offer)
		Refresh(offer)
	end
end

---------------------------------------------------------------------------------------------------------------
-- Purchases
---------------------------------------------------------------------------------------------------------------

local function Finish(p)
	if purchase == p then
		purchase = nil
	end
	if p.ticker then
		p.ticker:Cancel()
		p.ticker = nil
	end
	Forget(p.offer)
	if errorsMuted then
		-- A frame later: an error being handed out right now must not reach Blizzard's frame as well.
		C_Timer.After(0, UnmuteErrors)
	end
	ns.ReleaseQueued()
end

-- afterAll: the purchase was given up on and a chat line said so, so this one is always shown.
local function Announce(p, afterAll)
	if not db.announce and not afterAll then
		return
	end
	local item = ItemText(p.offer.itemKey, p.offer.link)
	local text
	if p.kind == "item" then
		text = string.format("bought %s for %s", item, Money(p.price))
	else
		text = string.format("bought %d %s for %s (%s each)", p.quantity, item, Money(p.totalPrice), Money(p.unitPrice))
	end
	text = text .. (afterAll and " after all." or ".")
	-- Blizzard flashed the server's error during this purchase, which reads as if it failed.
	if p.errorCode then
		text = text .. ' The "' .. (ErrorText(p.errorCode):gsub("%.$", "")) .. '" message did not stop it.'
	end
	Print(text)
end

local function Succeed(p)
	Log("bought", p.key)
	Finish(p)
	Announce(p)
	local left = p.kind == "item" and batches[p.key]
	if left then
		batches[p.key] = left > 1 and left - 1 or nil
	end
	if p.kind == "commodity" and p.quantity == 1 and db.announce and not db.amountTip then
		db.amountTip = true
		Print("to buy more than one, right-click or Shift-click a trade good's Buy button.")
	end
	local at = Now()
	bought[p.key] = at
	PlaySound(SOUNDKIT.LOOT_WINDOW_COIN_SOUND)
	Refresh(p.offer)
	-- The next cheapest is read during the flash, so a second buy is ready when it ends.
	if hovered and hovered.key == p.key and hovered.button:IsVisible() then
		Want(hovered, true)
	end
	C_Timer.After(BOUGHT_SECONDS, function()
		if bought[p.key] == at then
			bought[p.key] = nil
		end
		Refresh(p.offer)
	end)
end

local function Fail(p, message)
	Log("failed", p.key, message)
	Finish(p)
	if message then
		Print(message)
	end
	Refresh(p.offer)
	if hovered and hovered.key == p.key and hovered.button:IsVisible() then
		Want(hovered, true)
	end
end

local function Refused(p, code)
	if p.kind == "commodity" then
		C_AuctionHouse.CancelCommoditiesPurchase()
	end
	Fail(p, "the auction house refused that purchase (" .. ErrorText(code) .. "). Nothing was bought.")
end

-- No answer of its own came in time. A quote never buys anything, but a bid or confirm that went out still may.
local function GiveUp(p)
	if p.state ~= "buying" then
		if p.errorCode then
			Refused(p, p.errorCode)
		else
			if p.kind == "commodity" then
				C_AuctionHouse.CancelCommoditiesPurchase()
			end
			Fail(p, "no price came back from the auction house. Nothing was bought.")
		end
		return
	end
	if p.kind == "commodity" then
		C_AuctionHouse.CancelCommoditiesPurchase()
	end
	late = p
	p.lateUntil = Now() + LATE_SECONDS
	if p.errorCode then
		Fail(
			p,
			"the auction house answered with an error ("
				.. ErrorText(p.errorCode)
				.. ") and has not said whether the purchase went through. Check your mail before buying again."
		)
	else
		Fail(p, "no answer from the auction house. It may still go through: check your mail before buying again.")
	end
end

-- Gives up on the purchase if its answer has not come `seconds` from now; a later call moves the deadline.
local function Timeout(p, seconds)
	local deadline = Now() + seconds
	p.deadline = deadline
	C_Timer.After(seconds, function()
		if purchase == p and p.state ~= "quoted" and p.deadline == deadline then
			GiveUp(p)
		end
	end)
end

local function BoughtAfterAll()
	local p = late
	late = nil
	Log("bought after all", p.key)
	Announce(p, true)
end

-- Whether the given-up purchase is still waiting for an answer of this kind.
local function Late(kind)
	return late and late.kind == kind and Now() < late.lateUntil
end

-- A quote the player has not confirmed is given back when it runs out.
local function WatchQuote(p)
	if p.ticker then
		return
	end
	p.ticker = C_Timer.NewTicker(0.5, function()
		if purchase ~= p or p.state ~= "quoted" then
			if p.ticker then
				p.ticker:Cancel()
				p.ticker = nil
			end
			return
		end
		if C_AuctionHouse.GetQuoteDurationRemaining() <= 0 then
			Log("quote ran out", p.key)
			C_AuctionHouse.CancelCommoditiesPurchase()
			Finish(p)
			Refresh(p.offer)
		end
	end)
end

local function GiveBackQuote()
	local p = purchase
	if p and p.kind == "commodity" and p.state == "quoted" then
		Log("quote given back", p.key)
		C_AuctionHouse.CancelCommoditiesPurchase()
		Finish(p)
		Refresh(p.offer)
	end
end

local function OfferQuoteForClick(p)
	p.state = "quoted"
	p.auto = nil
	WatchQuote(p)
	Refresh(p.offer)
end

local function Confirm(p)
	p.state = "buying"
	p.confirmWhenReady = nil
	p.errorCode = nil
	Log("confirm", p.itemID, "x" .. p.quantity, "total", p.totalPrice, p.auto and "auto" or "click")
	calling = "ConfirmCommoditiesPurchase"
	C_AuctionHouse.ConfirmCommoditiesPurchase(p.itemID, p.quantity)
	calling = nil
	Timeout(p, PURCHASE_TIMEOUT)
	Refresh(p.offer)
end

local function BuyItem(slot)
	local offer = Offer(slot.rowData.itemKey, false)
	if not Usable(offer) then
		if not Waiting(offer) then
			Send(offer)
		end
		return
	end
	if offer.price > GetMoney() then
		return
	end
	-- A Shopping row shows the price its read found, so only the browse list can show a lower one.
	local wantsConfirm = (not slot.need and offer.price > slot.rowData.minPrice) or Expensive(offer.price)
	local confirmed = confirming
		and confirming.key == offer.key
		and confirming.auctionID == offer.auctionID
		and Now() < confirming.untilTime
	if wantsConfirm and not confirmed then
		local mine = { key = offer.key, auctionID = offer.auctionID, untilTime = Now() + CONFIRM_SECONDS }
		confirming = mine
		C_Timer.After(CONFIRM_SECONDS, function()
			if confirming == mine then
				confirming = nil
				Refresh(offer)
			end
		end)
		Refresh(offer)
		return
	end
	confirming = nil
	local p = {
		kind = "item",
		key = offer.key,
		offer = offer,
		auctionID = offer.auctionID,
		price = offer.price,
		state = "buying",
	}
	purchase = p
	Log("bid", p.key, "auction", p.auctionID, "buyout", p.price, "last search", lastSearch)
	if p.price % 100 ~= 0 then
		p.quiet = true
		MuteErrors()
	end
	C_AuctionHouse.PlaceBid(p.auctionID, p.price)
	Timeout(p, PURCHASE_TIMEOUT)
	Refresh(offer)
end

local function BuyCommodity(slot)
	local row = slot.rowData
	local offer = Offer(row.itemKey, true)
	local itemID = row.itemKey.itemID
	local p = purchase
	if p and p.key == offer.key then
		if p.state == "quoted" then
			Confirm(p)
		end
		return
	end
	if not Usable(offer) then
		if not Waiting(offer) then
			Send(offer)
		end
		return
	end
	local quantity = slot:Amount(offer)
	if row.minPrice * quantity > GetMoney() then
		return
	end
	-- A Shopping row shows what its read costs in all, so that total is what the click agrees to.
	local total, enough = Estimate(offer, quantity)
	p = {
		kind = "commodity",
		key = offer.key,
		offer = offer,
		itemID = itemID,
		quantity = quantity,
		expectUnit = row.minPrice,
		expectTotal = slot.need and enough and total or nil,
		state = "quoting",
	}
	purchase = p
	Log("quote asked", itemID, "x" .. quantity, "list", row.minPrice, "last search", lastSearch)
	C_AuctionHouse.StartCommoditiesPurchase(itemID, quantity)
	Timeout(p, PURCHASE_TIMEOUT)
	Refresh(offer)
end

---------------------------------------------------------------------------------------------------------------
-- Amount box (right-click on a trade good's button)
---------------------------------------------------------------------------------------------------------------

local function CloseAmountBox()
	if not amountBox or not amountBox:IsShown() then
		return
	end
	local closed = amountBox.closed
	amountBox.set, amountBox.closed = nil, nil
	amountBox:Hide()
	if GameTooltip:IsOwned(amountBox) then
		GameTooltip_Hide()
	end
	if closed then
		closed()
	end
end

-- The amount box left of `button`, holding `initial`: Enter hands what was typed to `set`, and `closed` runs as it
-- closes either way. The Buy column and the Post list share it.
local function OpenAmountBox(button, initial, title, text, set, closed)
	if not amountBox then
		amountBox = CreateFrame("EditBox", nil, UIParent, "InputBoxTemplate")
		amountBox:SetSize(46, 20)
		amountBox:SetNumeric(true)
		amountBox:SetMaxLetters(5)
		amountBox:SetAutoFocus(false)
		amountBox:SetFrameStrata("DIALOG")
		amountBox:SetJustifyH("CENTER")
		amountBox:SetScript("OnEnterPressed", function(self)
			local amount = tonumber(self:GetText())
			if amount and amount > 0 and self.set then
				self.set(amount)
			end
			self:ClearFocus()
			CloseAmountBox()
		end)
		amountBox:SetScript("OnEscapePressed", function(self)
			self:ClearFocus()
			CloseAmountBox()
		end)
		amountBox:SetScript("OnEditFocusLost", CloseAmountBox)
	end
	CloseAmountBox()
	amountBox.set, amountBox.closed = set, closed
	amountBox:ClearAllPoints()
	amountBox:SetPoint("RIGHT", button, "LEFT", -6, 0)
	amountBox:SetText(tostring(initial))
	amountBox:Show()
	amountBox:SetFocus()
	amountBox:HighlightText()
	GameTooltip:SetOwner(amountBox, "ANCHOR_TOP")
	GameTooltip_SetTitle(GameTooltip, title)
	GameTooltip_AddNormalLine(GameTooltip, text, true)
	GameTooltip:Show()
end
ns.OpenAmountBox = OpenAmountBox

function ns.AmountBoxShown()
	return amountBox ~= nil and amountBox:IsShown()
end

local function AskAmount(slot)
	local itemID = slot.rowData.itemKey.itemID
	-- Gear's amount lasts until those are bought; a trade good's is kept.
	local gearKey = not slot:Commodity() and slot.key or nil
	OpenAmountBox(
		slot.button,
		gearKey and (batches[gearKey] or 1) or Amount(itemID),
		"How many to buy",
		gearKey
				and "Type an amount and press Enter. Gear goes one per click, cheapest first, and the button counts down."
			or "Type an amount and press Enter. It is kept for this item.",
		function(amount)
			if gearKey then
				batches[gearKey] = amount > 1 and amount or nil
			else
				db.amounts[itemID] = amount > 1 and amount or nil
			end
		end,
		function()
			RefreshAll()
			if slot.button:IsVisible() and slot.button:IsMouseOver() then
				slot:ShowTooltip()
			end
		end
	)
end

---------------------------------------------------------------------------------------------------------------
-- Slots
---------------------------------------------------------------------------------------------------------------

-- A row's slot with its Buy button, a child of `parent`. The Shopping list's rows get theirs here too: a slot with a
-- `need` buys that many instead of the amount kept for the item.
local function NewSlot(row, parent)
	local slot = setmetatable({ row = row }, Slot)
	local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	button:SetSize(BUTTON_WIDTH, BUTTON_HEIGHT)
	button:SetNormalFontObject(GameFontNormalSmall)
	button:SetHighlightFontObject(GameFontHighlightSmall)
	button:SetDisabledFontObject(GameFontDisableSmall)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:SetMotionScriptsWhileDisabled(true)
	button:SetScript("OnClick", function(_, mouseButton)
		slot:OnClick(mouseButton)
	end)
	button:SetScript("OnEnter", function()
		slot:OnEnter()
	end)
	button:SetScript("OnLeave", function()
		slot:OnLeave()
	end)
	button:SetScript("OnHide", function()
		Unhover(slot)
	end)
	slot.button = button
	slots[row] = slot
	return slot
end
ns.NewSlot = NewSlot

local function SlotFor(row)
	local slot = slots[row]
	if not slot then
		slot = NewSlot(row, column)
		-- Rows span the scroll box, so their right edge is the column's left one.
		slot.button:SetPoint("LEFT", row, "RIGHT", (COLUMN_WIDTH - BUTTON_WIDTH) / 2, 0)
	end
	return slot
end

function Slot:Populate(rowData)
	self.rowData = rowData
	self.key = KeyOf(rowData.itemKey)
	self.button:Show()
	self:Update()
end

-- The row went back to Blizzard's pool.
function Slot:Clear()
	self.rowData = nil
	self.key = nil
	self.button:Hide()
end

-- Whether the row is a trade good; nil until the client has the item's info.
function Slot:Commodity()
	local key = self.key
	local commodity = kinds[key]
	if commodity == nil and self.rowData then
		local info = C_AuctionHouse.GetItemKeyInfo(self.rowData.itemKey)
		if info then
			commodity = info.isCommodity and true or false
			kinds[key] = commodity
		end
	end
	return commodity
end

-- How many of a trade good a click buys: what a Shopping row still needs, or all there is once its read says that is
-- less; else the amount kept for the item.
function Slot:Amount(offer)
	if not self.need then
		return Amount(self.rowData.itemKey.itemID)
	end
	if offer and Usable(offer) and offer.full and offer.available > 0 then
		return math.min(self.need, offer.available)
	end
	return self.need
end

function Slot:OnEnter()
	local row = self.row
	if row.HighlightTexture then
		row.HighlightTexture:Show()
	end
	Rest(self, REST_BUTTON)
	self:ShowTooltip()
end

function Slot:OnLeave()
	local row = self.row
	if row.HighlightTexture and not row:IsMouseOver() then
		row.HighlightTexture:Hide()
	end
	Unhover(self)
	GameTooltip_Hide()
end

function Slot:OnClick(mouseButton)
	local row = self.rowData
	local commodity = row and self:Commodity()
	if commodity == nil or row.totalQuantity == 0 or self.need == 0 then
		return
	end
	if self.need then
		-- The Want box says how many.
		if mouseButton == "RightButton" then
			return
		end
	elseif mouseButton == "RightButton" or IsShiftKeyDown() then
		-- Shift-click picks an amount at a vendor too.
		AskAmount(self)
		return
	end
	if ns.posting then
		return
	end
	if purchase and purchase.key ~= self.key then
		if purchase.state ~= "quoted" then
			return
		end
		GiveBackQuote()
	elseif purchase and purchase.kind == "item" then
		return
	end
	if commodity then
		BuyCommodity(self)
	else
		BuyItem(self)
	end
end

-- Shows `text` on the button, or `fallback` when it would not fit (a price is never cut short).
function Slot:SetLabel(text, fallback)
	local button = self.button
	button:SetText(text)
	if fallback and button:GetFontString():GetStringWidth() > button:GetWidth() - LABEL_MARGIN then
		button:SetText(fallback)
	end
end

local BOUGHT = Green("Bought")
local BUY_ANYWAY = Orange("Buy")
local CHOOSE_AMOUNT = HIGHLIGHT_FONT_COLOR:WrapTextInColorCode("Right-click or Shift-click to choose how many.")

-- The cheapest `amount` of a gear read's listings, your own left out: their total, and whether there were that many.
local function EstimateGear(offer, amount)
	local total, left = 0, amount
	for _, listing in ipairs(offer and offer.listings or {}) do
		if not listing.own then
			local take = math.min(left, listing.quantity)
			total = total + take * listing.price
			left = left - take
			if left == 0 then
				return total, true
			end
		end
	end
	return total, false
end
ns.EstimateGear = EstimateGear

-- A gear tooltip's last lines: how many of a batch are left to buy, and how to choose that.
local function AddBatchLines(tip, offer, left, need)
	if left then
		local total, enough = EstimateGear(offer, left)
		tip[#tip + 1] = enough and string.format("Buying %d, one per click: about %s in all.", left, Money(total))
			or string.format("Buying %d, one per click.", left)
	end
	if not need then
		tip[#tip + 1] = CHOOSE_AMOUNT
	end
end

-- The button's text, whether it can be clicked, and a shorter text for when the first does not fit. The lines
-- that explain it go into `tip` when one is given: only the tooltip needs them, and most calls come from a redraw.
function Slot:State(tip)
	local row = self.rowData
	if row.totalQuantity == 0 then
		if tip then
			tip[1] = "None for sale."
		end
		return "Buy", false
	end
	local commodity = self:Commodity()
	if commodity == nil then
		if tip then
			tip[1] = "Loading the item..."
		end
		return "Buy", false
	end
	local key = self.key
	local offer = offers[key]
	local p = purchase and purchase.key == key and purchase or nil
	local money = GetMoney()

	if bought[key] then
		if tip then
			tip[1] = "Bought."
		end
		return BOUGHT, false
	end
	local need = self.need
	if need == 0 and not p then
		if tip then
			tip[1] = "You have enough for your tracked recipes."
		end
		return Green("Done"), false
	end

	if commodity then
		local amount = self:Amount(offer)
		if p and p.state == "quoted" then
			local affordable = p.totalPrice <= money
			if tip then
				tip[1] = string.format("%d for %s (%s each).", p.quantity, Money(p.totalPrice), Money(p.unitPrice))
				if p.expectTotal then
					if p.totalPrice > p.expectTotal then
						tip[#tip + 1] = Orange("More than the row showed (" .. Money(p.expectTotal) .. ").")
					end
				elseif p.unitPrice > p.expectUnit then
					tip[#tip + 1] = Orange("More than the list shows (" .. Money(p.expectUnit) .. " each).")
				end
				tip[#tip + 1] = affordable and Green("Click to buy at this price.")
					or Red("You don't have enough gold.")
			end
			return Green(Money(p.totalPrice)), affordable, affordable and Green("Confirm") or "Confirm"
		elseif p then
			if tip then
				tip[1] = "Asking the auction house for the price..."
			end
			return "...", false
		end
		if offer and Waiting(offer) then
			if tip then
				tip[1] = "Reading the auctions..."
			end
			return "...", false
		end
		local label = amount > 1 and ("Buy " .. amount) or "Buy"
		local cost = row.minPrice * amount
		local read = offer and Usable(offer)
		if not read and offer and Known(offer) and offer.state == "none" then
			if tip then
				tip[1] = offer.reason == "own" and "Only your own are for sale." or "None for sale."
			end
			return label, false
		end
		local total, enough
		if read then
			total, enough = Estimate(offer, amount)
			if enough then
				cost = total
			end
		end
		local affordable = cost <= money
		if tip then
			tip[1] = amount > 1 and string.format("Buys %d, cheapest first.", amount) or "Buys one."
			if not need then
				tip[2] = CHOOSE_AMOUNT
			elseif amount < need then
				tip[2] = Orange(string.format("Only %d for sale of the %d you need.", amount, need))
			end
			if not read then
				tip[#tip + 1] = "Click to check the price first."
			elseif enough then
				tip[#tip + 1] = "About " .. Money(total) .. "."
			elseif offer.full then
				tip[#tip + 1] = Orange(string.format("Only %d for sale.", offer.available))
			end
			if not affordable then
				tip[#tip + 1] = Red("You don't have enough gold.")
			elseif db.autoConfirm then
				tip[#tip + 1] = need and "One click buys at this price. If it costs more, you confirm."
					or "One click buys when the price matches the list. If it costs more, you confirm."
			else
				tip[#tip + 1] = "The next click confirms the price."
			end
		end
		return label, affordable
	end

	local left = batches[key]
	if need then
		left = need > 1 and need or nil
	end
	local buy = left and ("Buy (" .. left .. ")") or "Buy"
	if p then
		if tip then
			tip[1] = "Buying..."
		end
		return "...", false
	end
	if offer and Waiting(offer) then
		if tip then
			tip[1] = "Reading the auctions..."
		end
		return "...", false
	end
	if offer and Usable(offer) then
		local price = offer.price
		if tip then
			tip[1] = "Cheapest: " .. Money(price) .. "."
		end
		if price > money then
			if tip then
				tip[2] = Red("You don't have enough gold.")
			end
			return buy, false
		end
		if confirming and confirming.key == key and confirming.auctionID == offer.auctionID then
			if tip then
				tip[2] = Orange("Click again to buy for " .. Money(price) .. ".")
			end
			return Orange(Money(price)), true, Orange("Confirm")
		end
		if price > row.minPrice and not need then
			if tip then
				tip[2] = Orange("More than the list shows: the cheaper ones are gone.")
				tip[3] = "Click twice to buy."
			end
			return BUY_ANYWAY, true
		end
		if tip then
			if Expensive(price) then
				tip[2] = "Click twice to buy (" .. Money(db.confirmAbove) .. " or more)."
			else
				tip[2] = Green("Click to buy.")
			end
			AddBatchLines(tip, offer, left, need)
		end
		return buy, true
	end
	if offer and Known(offer) and offer.state == "none" then
		if tip then
			tip[1] = offer.reason == "own" and "Only your own auctions are left."
				or offer.reason == "bids" and "These auctions only take bids."
				or "Nothing left to buy."
		end
		return "Buy", false
	end
	if row.minPrice > money then
		if tip then
			tip[1] = Red("You don't have enough gold.")
		end
		return "Buy", false
	end
	if tip then
		tip[1] = "Click to find the cheapest."
		AddBatchLines(tip, offer, left, need)
	end
	return buy, true
end

-- A hidden button keeps its text and state, so only a change is written to it.
function Slot:Update()
	if not self.rowData or not db then
		return
	end
	local text, enabled, fallback = self:State()
	local button = self.button
	if text ~= self.text or fallback ~= self.fallback then
		self.text, self.fallback = text, fallback
		self:SetLabel(text, fallback)
	end
	if enabled ~= self.enabled then
		self.enabled = enabled
		button:SetEnabled(enabled)
	end
	if GameTooltip:IsOwned(button) then
		self:ShowTooltip()
	end
end

local tipLines = {}

function Slot:ShowTooltip()
	if not self.rowData then
		return
	end
	wipe(tipLines)
	self:State(tipLines)
	GameTooltip:SetOwner(self.button, "ANCHOR_RIGHT")
	GameTooltip_SetTitle(GameTooltip, "Buy now")
	for _, line in ipairs(tipLines) do
		GameTooltip_AddNormalLine(GameTooltip, line, true)
	end
	GameTooltip:AddLine("Settings: /goingonce", 0.5, 0.5, 0.5)
	GameTooltip:Show()
end

function RefreshKey(key)
	if not key then
		return
	end
	for _, slot in pairs(slots) do
		if slot.key == key and slot.button:IsVisible() then
			slot:Update()
		end
	end
	ns.RefreshSellKey(key)
	ns.RefreshShoppingKey(key)
end

function Refresh(offer)
	RefreshKey(offer.key)
end

function RefreshAll()
	ns.RefreshSell()
	ns.RefreshShopping()
	if not column or not column:IsVisible() then
		return
	end
	for _, slot in pairs(slots) do
		if slot.rowData and slot.button:IsVisible() then
			slot:Update()
		end
	end
end

---------------------------------------------------------------------------------------------------------------
-- Set-up on Blizzard's auction house
---------------------------------------------------------------------------------------------------------------

-- Any item search but this addon's own read: Blizzard's list hears its refresh, as it does without this addon.
local function OnItemSearch(itemKey)
	local previous = lastSearch
	lastSearch = itemKey and KeyOf(itemKey) or nil
	Log("search", lastSearch)
	if not sending then
		Unmute()
	end
	-- Only the two rows whose search this was, or is now, show a different button.
	if previous ~= lastSearch then
		RefreshKey(previous)
		RefreshKey(lastSearch)
	end
end

local function OnBrowseSearch(name, query)
	lastSearch = nil
	freshBrowse = true
	listenUntil = Now() + BROWSE_SETTLE
	Unmute()
	Log("browse search")
	ns.OnBrowseQuery(name, query)
end

local function Hook(name, f)
	if C_AuctionHouse[name] then
		hooksecurefunc(C_AuctionHouse, name, f)
	end
end

-- Requests to the server besides the searches hooked above. These go out during a sweep without the player
-- asking (more rows as the list scrolls, Blizzard's look at your own auctions) or are part of a purchase, so the
-- list's mute outlasts them.
local REQUESTS = {
	"PlaceBid",
	"StartCommoditiesPurchase",
	"ConfirmCommoditiesPurchase",
	"CancelCommoditiesPurchase",
	"RequestMoreBrowseResults",
	"RequestMoreItemSearchResults",
	"RequestMoreCommoditySearchResults",
	"QueryOwnedAuctions",
	"QueryBids",
	"RequestOwnedAuctionBidderInfo",
}

-- The player's other requests: whatever the server answers them with, Blizzard's list hears it.
local PLAYER_REQUESTS = {
	"PostItem",
	"PostCommodity",
	"ConfirmPostItem",
	"ConfirmPostCommodity",
	"CancelAuction",
	"CancelSell",
	"SetFavoriteItem",
}

local function Brief(...)
	local parts = {}
	for i = 1, select("#", ...) do
		local value = select(i, ...)
		if type(value) == "table" then
			parts[#parts + 1] = value.itemID and KeyOf(value) or "{}"
		else
			parts[#parts + 1] = tostring(value)
		end
	end
	return table.concat(parts, " ")
end

-- Blizzard's scroll box says so on every layout, and when the list moves. A refresh scrolls to the top within one
-- frame, so what the position was before that frame is kept apart.
local function OnScroll(_, percent)
	local now = Now()
	if now ~= scrollAt then
		scrollBefore = scrollPercent
		scrollAt = now
	end
	if percent ~= scrollPercent then
		scrollPercent = percent
		scrolledAt = now
	end
end

-- An item search makes the server refresh the browse results (to update that item's price; Auctionator notes
-- this too), and Blizzard answers any refresh by scrolling the list to the top. Only a new browse search should.
-- Scrolling back re-lays the visible rows from this addon's code: the one place Blizzard's list runs tainted.
local function KeepScroll(list)
	if freshBrowse then
		freshBrowse = false
		scrollPercent, scrollBefore = 0, 0
		return
	end
	local percent = Now() == scrollAt and scrollBefore or scrollPercent
	if percent > 0 and list.isInitialized then
		list.ScrollBox:SetScrollPercentage(percent, true)
	end
end

-- Blizzard's table builder for the list, made on the list's first show (ItemList:Init). Rows come and go through
-- it: AddRow and Arrange both end in ArrangeCells, a released row in RemoveRow.
local function FollowRows(builder, displayRow, removeRow)
	hooksecurefunc(builder, "ArrangeCells", function(_, row)
		local data = row.rowData
		if data and data.itemKey and data.minPrice then
			displayRow(row)
		end
	end)
	hooksecurefunc(builder, "RemoveRow", function(_, row)
		removeRow(row)
	end)
end

-- The Buy column. UpdateTableBuilderLayout sizes the table to ScrollBox:GetWidth(), so a scroll box one column
-- narrower makes Blizzard lay out a narrower table itself; writing into its table builder instead (the first
-- version's extra column) tainted every browse update.
-- Moves the frame's anchors that `pick` chooses sideways, keeping the others. Read first: setting an anchor can
-- move it in the frame's list of anchors.
local function Nudge(frame, dx, pick)
	local anchors = {}
	for i = 1, frame:GetNumPoints() do
		anchors[i] = { frame:GetPoint(i) }
	end
	for _, a in ipairs(anchors) do
		if pick(a[1], a[2]) then
			frame:SetPoint(a[1], a[2], a[3], a[4] + dx, a[5])
		end
	end
end

local function MakeColumn(list)
	local box, bar, headers = list.ScrollBox, list.ScrollBar, list.HeaderContainer
	Nudge(box, -COLUMN_WIDTH, function(point)
		return point:find("RIGHT", 1, true) ~= nil
	end)
	-- The scroll bar hangs off the scroll box's right edge; it stays where it was.
	Nudge(bar, COLUMN_WIDTH, function(_, relativeTo)
		return relativeTo == box
	end)
	-- So the mouse wheel over the column scrolls the list, in Blizzard's own handler.
	box:SetHitRectInsets(0, -COLUMN_WIDTH, 0, 0)

	column = CreateFrame("Frame", "GoingOnceColumn", list)
	column:SetPoint("TOPLEFT", box, "TOPRIGHT")
	column:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", COLUMN_WIDTH, 0)
	column:SetClipsChildren(true)

	local header = CreateFrame("Button", nil, headers, "AuctionHouseTableHeaderStringTemplate")
	header:Init({}, "Buy")
	header:SetPoint("TOPRIGHT")
	header:SetPoint("BOTTOMRIGHT")
	header:SetWidth(COLUMN_WIDTH + HEADER_OVERLAP)
end

-- Forever has no quantity sort in SendBrowseQuery. Order the loaded rows by the same totalQuantity the
-- Available cells display. Keep the server's order for ties and leave its results in place for paging.
local function SetUpAvailableSort(list)
	-- The enabled button under the mouse needs its own native hover texture. Leave the background, label and
	-- arrow to the quantity header underneath so each is drawn once.
	local header =
		CreateFrame("Button", "GoingOnceAvailableHeader", list.HeaderContainer, "ColumnDisplayButtonShortTemplate")
	header.Left:Hide()
	header.Middle:Hide()
	header.Right:Hide()
	header:Hide()

	local descending -- nil while a Blizzard column controls the order
	local source, indices
	local overlays = {}

	local function SortedEntry(index)
		local results = browse.browseResults
		-- A refresh replaces the table, whereas a new page appends to the same table.
		if results ~= source or #indices ~= #results then
			source, indices = results, {}
			for i = 1, #results do
				indices[i] = i
			end
			table.sort(indices, function(a, b)
				local left, right = results[a].totalQuantity, results[b].totalQuantity
				if left == right then
					return a < b
				elseif descending then
					return left > right
				end
				return left < right
			end)
		end
		return results[indices[index]]
	end

	local function RemoveRow(row)
		local overlay = overlays[row]
		if overlay and overlay.oldAlpha ~= nil then
			overlay:Hide()
			slots[overlay]:Clear()
			row:SetAlpha(overlay.oldAlpha)
			overlay.oldAlpha = nil
		end
		if slots[row] then
			slots[row]:Clear()
		end
	end

	-- Keep Blizzard's rows and scroll box intact for ordinary browsing. The overlay uses the same row and
	-- cell templates, anchored to the real cells so it follows scrolling and the optional Skill/Level column.
	local function DisplayRow(row)
		if descending == nil then
			if row.rowData then
				SlotFor(row):Populate(row.rowData)
			end
			return
		end
		local index = row:GetElementData()
		local data = SortedEntry(index)
		if not data then
			RemoveRow(row)
			return
		end
		local overlay = overlays[row]
		if not overlay then
			overlay = CreateFrame("Button", nil, row:GetParent(), "AuctionHouseFavoritableLineTemplate")
			overlay:SetAllPoints(row)
			overlay:SetFrameLevel(row:GetFrameLevel() + 3)
			overlay:GetNormalTexture():SetAlpha(0)
			overlay.cells = {}
			overlay.byTemplate = {}
			overlays[row] = overlay
		end
		if overlay.oldAlpha == nil then
			overlay.oldAlpha = row:GetAlpha()
			row:SetAlpha(0)
		end
		if slots[row] then
			slots[row]:Clear()
		end
		overlay.rowData = data
		for _, cell in ipairs(overlay.cells) do
			cell:Hide()
		end
		wipe(overlay.cells)
		for i, columnInfo in ipairs(list.tableBuilder:GetColumns()) do
			local template = columnInfo.pool:GetTemplate()
			local cell = overlay.byTemplate[template]
			if not cell then
				cell = CreateFrame("Frame", nil, overlay, template)
				overlay.byTemplate[template] = cell
			end
			overlay.cells[i] = cell
			cell:ClearAllPoints()
			cell:SetAllPoints(row.cells[i])
			cell:Init(unpack(columnInfo.args))
			cell.rowData = data
			cell:Populate(data, index)
			cell:Show()
		end
		overlay:Show()
		SlotFor(overlay):Populate(data)
	end

	-- Category changes rebuild and reuse the header frames (Recipes also has a Skill column).
	local function UpdateHeader()
		local builder = list.tableBuilder
		local target
		if builder then
			for native in builder:EnumerateHeaders() do
				if native:GetText() == AUCTION_HOUSE_BROWSE_HEADER_QUANTITY then
					target = native
				elseif descending ~= nil and native.sortOrder then
					native.Arrow:Hide()
				end
			end
		end
		if target then
			header:ClearAllPoints()
			header:SetAllPoints(target)
			header:SetFrameLevel(target:GetFrameLevel() + 1)
			if descending == nil then
				target.Arrow:Hide()
			else
				local state = AuctionHouseSortOrderState
				target:SetArrowState(descending and state.PrimaryReversed or state.PrimarySorted)
			end
		end
		header:SetShown(target ~= nil)
	end

	header:SetScript("OnClick", function()
		descending = not descending
		source = nil
		UpdateHeader()
		if list.ScrollBox:GetScrollPercentage() > 0 then
			list.ScrollBox:ScrollToBegin()
		end
		for _, row in ipairs(list.ScrollBox:GetFrames()) do
			DisplayRow(row)
		end
	end)
	local function Stop()
		if descending ~= nil then
			descending, source, indices = nil, nil, nil
			for _, row in ipairs(list.ScrollBox:GetFrames()) do
				RemoveRow(row)
				DisplayRow(row)
			end
			browse:UpdateHeaders()
		end
	end
	hooksecurefunc(browse, "SetSortOrder", Stop)
	hooksecurefunc(browse, "Reset", Stop)
	hooksecurefunc(browse, "UpdateHeaders", UpdateHeader)
	hooksecurefunc(list, "UpdateTableBuilderLayout", UpdateHeader)
	UpdateHeader()
	return DisplayRow, RemoveRow
end

local function SetUp()
	if setUp then
		return
	end
	setUp = true
	sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }
	browse = AuctionHouseFrame.BrowseResultsFrame
	browseList = browse.ItemList

	MakeColumn(browseList)
	local displayRow, removeRow = SetUpAvailableSort(browseList)
	-- On the auction house frame, not the column: the Post list's rows rest the mouse with it while the column is hidden.
	pointer = CreateFrame("Frame", nil, AuctionHouseFrame)
	pointer:Hide()
	pointer:SetScript("OnUpdate", WatchPointer)
	if browseList.tableBuilder then
		FollowRows(browseList.tableBuilder, displayRow, removeRow)
	else
		local following = false
		hooksecurefunc(browseList, "Init", function(list)
			if not following and list.tableBuilder then
				following = true
				FollowRows(list.tableBuilder, displayRow, removeRow)
			end
		end)
	end

	-- Only the browse list uses this cell (AuctionHouseTableBuilder.GetBrowseListLayout); its cells are made when
	-- rows first show, after this, so each one copies the hooked methods. The cell's row is its parent.
	local cellMixin = AuctionHouseTableCellItemDisplayMixin
	-- For the item's info arriving after the row was drawn. Blizzard also calls this while it fills a cell, before
	-- the cell moves to its row: its parent is then the row it came from, which shows other data.
	hooksecurefunc(cellMixin, "UpdateDisplay", function(cell)
		local slot = slots[cell:GetParent()]
		if slot and slot.rowData and slot.rowData == cell.rowData then
			slot:Update()
			if hovered == slot then
				Rest(slot, restFor)
			end
		end
	end)
	hooksecurefunc(cellMixin, "OnLineEnter", function(cell)
		local slot = slots[cell:GetParent()]
		if slot and slot.rowData then
			Rest(slot, REST_ROW)
		end
	end)
	hooksecurefunc(cellMixin, "OnLineLeave", function(cell)
		local slot = slots[cell:GetParent()]
		if slot then
			Unhover(slot)
		end
	end)

	hooksecurefunc(browseList, "Reset", KeepScroll)
	browseList.ScrollBox:RegisterCallback(ScrollBoxListMixin.Event.OnScroll, OnScroll, column)

	Hook("SendSearchQuery", OnItemSearch)
	Hook("SendSellSearchQuery", OnItemSearch)
	Hook("RefreshItemSearchResults", OnItemSearch)
	Hook("RefreshCommoditySearchResults", function(itemID)
		OnItemSearch({ itemID = itemID })
	end)
	Hook("SendBrowseQuery", function(query)
		OnBrowseSearch("SendBrowseQuery", query)
	end)
	Hook("SearchForFavorites", function()
		OnBrowseSearch("SearchForFavorites")
	end)
	Hook("SearchForItemKeys", function()
		OnBrowseSearch("SearchForItemKeys")
	end)
	Hook("ReplicateItems", function()
		lastSearch = nil
		Unmute()
		Log("sent", "ReplicateItems")
	end)
	-- The other requests, from any addon or Blizzard, so the log shows what an error may have answered.
	for _, name in ipairs(REQUESTS) do
		Hook(name, function(...)
			Log("sent", name, Brief(...))
		end)
	end
	for _, name in ipairs(PLAYER_REQUESTS) do
		Hook(name, function(...)
			Unmute()
			Log("sent", name, Brief(...))
		end)
	end

	ns.SetUpStatus()
	ns.SetUpSell()
	ns.SetUpShopping()
end

local function Reset()
	if purchase then
		if purchase.kind == "commodity" then
			C_AuctionHouse.CancelCommoditiesPurchase()
		end
		Finish(purchase)
	end
	purchase = nil
	confirming = nil
	queued = nil
	hovered = nil
	lastSearch = nil
	listenUntil = nil
	Unmute()
	if pointer then
		pointer:Hide()
	end
	wipe(offers)
	wipe(commodityOffers)
	wipe(kinds)
	wipe(bought)
	wipe(batches)
	if amountBox then
		amountBox:Hide()
	end
end

---------------------------------------------------------------------------------------------------------------
-- Settings: Options > AddOns > Going Once
---------------------------------------------------------------------------------------------------------------

-- Blizzard's rows put their control 80 left of the row's centre (SettingsCheckboxControlMixin); these rows line up
-- with that.
local CONTROL_X = -80
-- MoneyInputFrameTemplate: its three boxes and the gaps between them, and the left border its gold box draws 5
-- outside itself (MoneyFrameEditBoxTemplate).
local MONEY_WIDTH = 70 + 10 + 48 + 10 + 48
local MONEY_BORDER = 5

-- A settings row for an amount of money: the game's gold, silver and copper boxes where a slider would be. Its
-- template is in GoingOnce.xml (only XML makes templates); Blizzard's settings list runs each row's code in
-- securecallfunction, so this row cannot taint the rest of the panel.
GoingOnceMoneyControlMixin = CreateFromMixins(SettingsControlMixin)

local moneyInputs = 0

function GoingOnceMoneyControlMixin:OnLoad()
	SettingsControlMixin.OnLoad(self)
	-- Blizzard's money input names its boxes after itself ($parentGold), so each copy needs a name of its own.
	moneyInputs = moneyInputs + 1
	local input = CreateFrame("Frame", "GoingOnceMoneyInput" .. moneyInputs, self, "MoneyInputFrameTemplate")
	input:SetPoint("LEFT", self, "CENTER", CONTROL_X + MONEY_BORDER, 0)
	MoneyInputFrame_SetOnValueChangedFunc(input, function()
		self:OnMoneyChanged()
	end)
	self.Input = input
	local hint = self:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	hint:SetPoint("LEFT", input, "RIGHT", 10, 0)
	self.Hint = hint
end

function GoingOnceMoneyControlMixin:Init(initializer)
	SettingsControlMixin.Init(self, initializer)
	self:SetValue(self:GetSetting():GetValue())
end

function GoingOnceMoneyControlMixin:SetValue(value)
	local input = self.Input
	if MoneyInputFrame_GetCopper(input) ~= value then
		-- Not MoneyInputFrame_SetCopper: it counts the text-change events it expects to come after it returns, and
		-- miscounts where they fire inside SetText (forever_sim).
		local gold = math.floor(value / COPPER_PER_GOLD)
		local silver = math.floor(value % COPPER_PER_GOLD / COPPER_PER_SILVER)
		local copper = value % COPPER_PER_SILVER
		self.updating = true
		input.gold:SetText(gold > 0 and tostring(gold) or "")
		input.silver:SetText(silver > 0 and tostring(silver) or "")
		input.copper:SetText(copper > 0 and tostring(copper) or "")
		self.updating = nil
	end
	self.Hint:SetText(value == 0 and (self.data.options.zeroText or "") or "")
end

function GoingOnceMoneyControlMixin:OnMoneyChanged()
	if not self.data or self.updating then
		return
	end
	local copper = MoneyInputFrame_GetCopper(self.Input)
	local setting = self:GetSetting()
	if setting:GetValue() ~= copper then
		setting:SetValue(copper)
	end
end

-- A settings row with a button, lined up with the other rows' controls and as wide as the money boxes: Blizzard's
-- own button row (CreateSettingsButtonInitializer) starts its button 40 further right.
GoingOnceButtonControlMixin = CreateFromMixins(SettingsListElementMixin)

function GoingOnceButtonControlMixin:OnLoad()
	SettingsListElementMixin.OnLoad(self)
	local button = CreateFrame("Button", nil, self, "UIPanelButtonTemplate")
	button:SetSize(MONEY_BORDER + MONEY_WIDTH, 22)
	button:SetPoint("LEFT", self, "CENTER", CONTROL_X, 0)
	button:SetScript("OnEnter", function()
		GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
		GameTooltip_SetTitle(GameTooltip, self.data.name)
		GameTooltip_AddNormalLine(GameTooltip, self.data.tooltip, true)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	self.Button = button
end

function GoingOnceButtonControlMixin:Init(initializer)
	SettingsListElementMixin.Init(self, initializer)
	self.Button:SetText(self.data.buttonText)
	self.Button:SetScript("OnClick", self.data.onClick)
end

-- Rows go in through Settings.RegisterInitializer, as SkillUp Forever does: on Forever, rows inserted with
-- Settings.CreateCheckbox taint the settings search, and the stock dropdown trips a menu assertion.
local function RegisterSettings()
	local category = Settings.RegisterVerticalLayoutCategory("Going Once")
	settingsCategory = category

	local function Checkbox(key, name, tooltip)
		local setting = Settings.RegisterAddOnSetting(
			category,
			"GoingOnce_" .. key,
			key,
			db,
			Settings.VarType.Boolean,
			name,
			DEFAULTS[key]
		)
		setting:SetValueChangedCallback(function()
			RefreshAll()
			ns.SettingsChanged()
		end)
		Settings.RegisterInitializer(category, Settings.CreateCheckboxInitializer(setting, nil, tooltip))
	end

	Checkbox(
		"autoConfirm",
		"Buy trade goods on one click",
		"When the price the auction house quotes matches the list, the first click buys. When it costs more, the button shows the total and a second click buys."
	)

	local gear = Settings.RegisterAddOnSetting(
		category,
		"GoingOnce_confirmAbove",
		"confirmAbove",
		db,
		Settings.VarType.Number,
		"Second click for gear from",
		DEFAULTS.confirmAbove
	)
	gear:SetValueChangedCallback(RefreshAll)
	Settings.RegisterInitializer(
		category,
		Settings.CreateControlInitializer(
			"GoingOnceMoneyControlTemplate",
			gear,
			{ zeroText = "Never" },
			"Gear at this price or more needs a second click; leave it at 0 for never. Gear that costs more than the list shows always needs one."
		)
	)

	Checkbox(
		"scanOnOpen",
		"Scan prices when the auction house opens",
		"Going Once reads every item's cheapest price and how many are listed, at most every 15 minutes for each auction house. The scan pauses while the Sell tab is open, and a click on the line under the list pauses it or lets it go on. Hold Shift as you open the auction house to skip it. While Auctionator or AHDB is loaded, Going Once keeps the prices their scans find instead."
	)

	Checkbox(
		"tooltipPrices",
		"Auction prices in item tooltips",
		"Your faction's auction house and the neutral one, each with how long ago the price was seen."
	)

	Checkbox(
		"sellList",
		"Post list beside the Sell tab",
		"Everything in your bags the auction house takes, with a Post button: one click posts it at the price listed."
	)

	Checkbox(
		"postAboveFew",
		"Post above a few cheap listings",
		"When a few listings (a quarter of all listed at most) sit under a jump in price of a quarter or more, Post uses the price above the jump: the next buyer takes those few anyway. Off: Post uses the cheapest and warns. Either way, right-click or Shift-click Post for the other price."
	)

	Checkbox("hideJunk", "Hide junk in the Post list", "Gray items stay off the Post list: a vendor buys them.")

	Checkbox("announce", "Chat lines", "A chat line after every purchase, post and scan, with the item and the price.")

	Checkbox(
		"shoppingList",
		"Shopping list for tracked recipes",
		"Tick Track Recipe in the Professions window and choose how many to make in the Want box beside it. The Buy tab then opens with the reagents you still need, after your bags, bank and mail, each with a Buy button for the missing amount. Any search you make takes its place."
	)

	Checkbox(
		"craftCost",
		"Craft cost in the tracker's menu",
		"Right-click a tracked recipe in the objective tracker to whisper what its reagents cost to whoever whispered you last or to your target, or to put it in your chat box."
	)

	Settings.RegisterInitializer(
		category,
		Settings.CreateElementInitializer("GoingOnceButtonControlTemplate", {
			name = "Saved trade good amounts",
			tooltip = "Every trade good goes back to buying one at a time. Right-click or Shift-click a trade good's Buy button to choose how many.",
			buttonText = "Forget",
			onClick = function()
				wipe(db.amounts)
				RefreshAll()
				Print("trade goods buy one at a time again.")
			end,
		})
	)

	Settings.RegisterAddOnCategory(category)
end

-- The settings panel opens through the client's own opener: Blizzard's Lua wrapper (Settings.OpenToCategory)
-- runs its gamepad focus code under the caller and is refused from addon code (ForeverCore does the same).
local function OpenSettings()
	if not settingsCategory then
		return
	end
	if InCombatLockdown() then
		Print("the settings open after combat.")
		return
	end
	local open = C_SettingsUtil and C_SettingsUtil.OpenSettingsPanel
	if open then
		securecallfunction(open, settingsCategory:GetID())
	else
		Print("Esc, Options, AddOns, Going Once.")
	end
end

-- What Prices.lua, Tooltip.lua and Sell.lua share from this file.
ns.Now = Now
ns.KeyOf = KeyOf
ns.Money = Money
ns.Green = Green
ns.Orange = Orange
ns.Red = Red
ns.Print = Print
ns.Log = Log
ns.ItemText = ItemText
ns.ErrorText = ErrorText
ns.offers = offers
ns.kinds = kinds
ns.Offer = Offer
ns.Estimate = Estimate
ns.Send = Send
ns.Waiting = Waiting
ns.Fresh = Fresh
ns.Forget = Forget
ns.Rest = Rest
ns.Unhover = Unhover
ns.REST_ROW = REST_ROW
ns.REST_BUTTON = REST_BUTTON
ns.CONFIRM_SECONDS = CONFIRM_SECONDS
ns.SetLabel = function(button, text, fallback)
	button:SetText(text)
	if fallback and button:GetFontString():GetStringWidth() > button:GetWidth() - LABEL_MARGIN then
		button:SetText(fallback)
	end
end
ns.PurchaseInFlight = function()
	return purchase ~= nil
end
-- Whether the player is buying or posting, or about to: a scan sends no page meanwhile, so none goes out while a
-- quote is open, and reads do not queue behind pages. Hover state is no guide here: each page redraws Blizzard's
-- rows, which hides and shows their Buy buttons.
ns.PlayerBusy = function()
	return purchase ~= nil
		or ns.posting ~= nil
		or (queued ~= nil and queued.state == "loading")
		or (amountBox ~= nil and amountBox:IsShown())
		or not Passed(ownSearchAt, READ_HOLD)
end
-- When this addon's last read went out: the browse refresh it causes may come up to REFRESH_WINDOW later.
ns.REFRESH_WINDOW = REFRESH_WINDOW
ns.LastReadAt = function()
	return ownSearchAt
end

---------------------------------------------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------------------------------------------

local events = CreateFrame("Frame")
local handlers = {}

function handlers.ADDON_LOADED(name)
	if name == ADDON then
		GoingOnceDB = GoingOnceDB or {}
		db = GoingOnceDB
		for key, value in pairs(DEFAULTS) do
			if db[key] == nil then
				db[key] = value
			end
		end
		db.amounts = db.amounts or {}
		db.log = db.log or {}
		ns.db = db
		ns.LoadPrices()
		RegisterSettings()
		ns.RecipeSettingsChanged()
		if C_AddOns.IsAddOnLoaded("Blizzard_AuctionHouseUI") then
			SetUp()
		end
	elseif name == "Blizzard_AuctionHouseUI" and db then
		SetUp()
	elseif name == "Blizzard_Professions" and db then
		ns.SetUpWantBox()
	end
end

function handlers.ITEM_SEARCH_RESULTS_UPDATED(itemKey)
	local offer = itemKey and offers[KeyOf(itemKey)]
	if offer and not offer.commodity and not (purchase and purchase.key == offer.key) then
		Read(offer)
	end
end
handlers.ITEM_SEARCH_RESULTS_ADDED = handlers.ITEM_SEARCH_RESULTS_UPDATED

function handlers.COMMODITY_SEARCH_RESULTS_UPDATED(itemID)
	local offer = commodityOffers[itemID]
	if offer then
		Read(offer)
	end
end
handlers.COMMODITY_SEARCH_RESULTS_ADDED = handlers.COMMODITY_SEARCH_RESULTS_UPDATED

-- The answer to a browse search, or the refresh an item search causes: the same event. With none of this addon's
-- reads sent lately it can only be the answer, and nothing more is awaited.
function handlers.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED()
	if muted then
		Log("refresh not shown")
	elseif Passed(ownSearchAt, REFRESH_WINDOW) then
		listenUntil = nil
	end
	ns.OnBrowseResults()
end

-- The next page of a browse search: a scan's, or the list scrolled to its end.
function handlers.AUCTION_HOUSE_BROWSE_RESULTS_ADDED(added)
	ns.OnBrowseResults(added or {})
end

function handlers.AUCTION_HOUSE_BROWSE_FAILURE()
	listenUntil = nil
	ns.OnBrowseFailure()
end

local function ItemBought(auctionID)
	local p = purchase
	if p and p.kind == "item" and p.auctionID == auctionID then
		ns.OnBought(p.offer.itemKey.itemID, 1)
		Succeed(p)
	elseif Late("item") and late.auctionID == auctionID then
		ns.OnBought(late.offer.itemKey.itemID, 1)
		BoughtAfterAll()
	end
end

function handlers.AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID)
	Log("event purchase completed", auctionID)
	ItemBought(auctionID)
end

-- The "You won an auction" line; it names the auction, so it settles a bid as surely as the event above.
function handlers.AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION(notification, _, auctionID)
	Log("event notification", notification, auctionID)
	if notification == Enum.AuctionHouseNotification.AuctionWon and auctionID then
		ItemBought(auctionID)
	end
end

-- The errors only a bid gets, so they end an item purchase at once.
local BID_ERRORS = {}
for _, name in ipairs({
	"NotEnoughMoney",
	"HigherBid",
	"BidIncrement",
	"BidOwn",
	"ItemNotFound",
	"MinBid",
	"DoubleBid",
	"ItemNotAvailable",
}) do
	local code = Enum.AuctionHouseError[name]
	if code then
		BID_ERRORS[code] = true
	end
end

-- Blizzard's frame flashes the error text. Any error but a bid's may answer another request, so the purchase keeps
-- waiting for its own answer a little longer, and only then says what failed.
function handlers.AUCTION_HOUSE_SHOW_ERROR(code)
	local p = purchase
	Log("event error", code, p and p.key, p and p.state)
	ns.OnAuctionError(code)
	if errorsMuted then
		if p and p.quiet and code == COPPER_ERROR then
			return
		end
		FlashError(code)
	end
	if not p or p.state == "quoted" then
		return
	end
	if p.kind == "item" and BID_ERRORS[code] then
		Refused(p, code)
		return
	end
	p.errorCode = code
	if p.deadline - Now() > ERROR_GRACE then
		Timeout(p, ERROR_GRACE)
	end
end

function handlers.COMMODITY_PRICE_UPDATED(unitPrice, totalPrice)
	local p = purchase
	Log("event quote", unitPrice, totalPrice, p and p.state)
	if not p or p.kind ~= "commodity" or p.state ~= "quoting" then
		return
	end
	p.unitPrice, p.totalPrice = unitPrice, totalPrice
	p.state = "quoted"
	-- An error while quoting answered something else.
	p.errorCode = nil
	local asShown
	if p.expectTotal then
		asShown = totalPrice <= p.expectTotal
	else
		asShown = unitPrice <= p.expectUnit
	end
	if db.autoConfirm and asShown and totalPrice <= GetMoney() and not Expensive(totalPrice) then
		p.auto = true
		if C_AuctionHouse.IsThrottledMessageSystemReady() then
			Confirm(p)
			return
		end
		p.confirmWhenReady = true
	end
	WatchQuote(p)
	Refresh(p.offer)
end

function handlers.COMMODITY_PRICE_UNAVAILABLE()
	local p = purchase
	Log("event quote unavailable", p and p.state)
	if p and p.kind == "commodity" and p.state == "quoting" then
		C_AuctionHouse.CancelCommoditiesPurchase()
		Fail(p, AUCTION_HOUSE_DIALOG_PRICE_UNAVAILABLE)
	end
end

function handlers.COMMODITY_PURCHASE_SUCCEEDED()
	local p = purchase
	Log("event commodity bought", p and p.state)
	-- First, so the Shopping list's rows know it is on its way before they are drawn again.
	ns.OnCommodityBought()
	if p and p.kind == "commodity" and p.state == "buying" then
		Succeed(p)
	elseif not p and Late("commodity") then
		BoughtAfterAll()
	end
end

function handlers.COMMODITY_PURCHASE_FAILED()
	local p = purchase
	Log("event commodity failed", p and p.state)
	if p and p.kind == "commodity" and p.state == "buying" then
		Fail(p, "the purchase did not go through. Nothing was bought.")
	end
end

function handlers.AUCTION_HOUSE_THROTTLED_SYSTEM_READY()
	local p = purchase
	if p and p.confirmWhenReady then
		Confirm(p)
	elseif queued and not Busy() then
		Send(queued, queued.refresh)
	end
	ns.OnThrottleReady()
end

function handlers.AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED()
	Log("event message dropped")
	local slot = hovered
	local offer = slot and slot.key and offers[slot.key]
	if offer and offer.state == "loading" then
		queued = offer
	end
end

-- If the client ever wants a click for the confirm, fall back to the Confirm button for good. The refused call
-- never reached the server, so the quote is still open for that click.
function handlers.ADDON_ACTION_BLOCKED(addon, action)
	local confirm = calling == "ConfirmCommoditiesPurchase"
		or tostring(action):find("ConfirmCommoditiesPurchase", 1, true)
	if addon ~= ADDON or not confirm then
		return
	end
	Log("blocked", action)
	db.autoConfirm = false
	Print("the game wants a click to confirm trade goods, so the button now asks for one.")
	local p = purchase
	if p and p.kind == "commodity" and p.state == "buying" and p.auto then
		OfferQuoteForClick(p)
	end
end
handlers.ADDON_ACTION_FORBIDDEN = handlers.ADDON_ACTION_BLOCKED

function handlers.AUCTION_HOUSE_SHOW()
	ns.OnAuctionHouseShow()
end

function handlers.AUCTION_HOUSE_CLOSED()
	Reset()
	ns.OnAuctionHouseClosed()
end

function handlers.PLAYER_MONEY()
	RefreshAll()
end

events:SetScript("OnEvent", function(_, event, ...)
	handlers[event](...)
end)
for event in pairs(handlers) do
	events:RegisterEvent(event)
end

SLASH_GOINGONCE1 = "/goingonce"
SlashCmdList.GOINGONCE = OpenSettings
