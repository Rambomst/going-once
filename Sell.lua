-- Going Once: a Post list beside the auction house's Sell tab. It shows what in your bags the auction house takes,
-- most valuable first, with a Post button each: rest the mouse on a row and Going Once reads what it sells for, then
-- one click posts it at the cheapest price listed (a trade good: every one you carry; anything else: one copy), for
-- as long as the Sell tab's duration says. A right-click chooses how many a click posts, and a Ctrl-click posts every
-- one. A few cheap listings under a jump in price (offer.thin) are skipped, or only warned about with
-- db.postAboveFew off; a Shift-click posts at the other of the two prices.
--
-- Posts go to C_AuctionHouse from the click (PostItem and PostCommodity need one), never through Blizzard's sell
-- frame. The server asks to confirm a post that would outlast the weekly maintenance (CONFIRM_AUCTION_POSTING_TEXT),
-- and Blizzard's dialog for that can only confirm its own sell frame's post, so while one of these posts is out
-- Blizzard's frame does not hear the warning and the Post button asks for the second click instead.
local _, ns = ...

local MIN_PANEL_WIDTH = 300
local PANEL_GAP = 2
local ROW_HEIGHT = 20
local POST_WIDTH, POST_HEIGHT = 70, 18
-- How long a post waits for the auction house's answer, a confirmation for its click, and the flash after it.
local POST_SECONDS = 10
local CONFIRM_SECONDS = 8
local POSTED_SECONDS = 0.8
local DURATION_CVAR = "auctionHouseDurationDropdown"
local WARNING_EVENT = "AUCTION_HOUSE_POST_WARNING"
local DURATIONS = { AUCTION_DURATION_ONE, AUCTION_DURATION_TWO, AUCTION_DURATION_THREE }

local panel, scrollBox, hint, empty
-- What the list shows, most valuable first; each row frame's slot follows the Buy column's (rowData, key, button,
-- Commodity), so resting the mouse on it reads the item as a Buy row does.
local rows = {}
local frames = {}
-- Each row's value when it first showed since the Sell tab opened, which is what the list sorts by: a post, a read's
-- price and the bags changing would otherwise move rows under the mouse.
local ranks = {}
-- The post in flight: { key, row, commodity, location, duration, quantity, price, state = "posting" | "confirm" }.
-- Copies of an item (multi) go up an auction at a time, so it also has asked, carried (copies in the bags when
-- clicked) and how many are up by each sign of it: created events, the multisell count, copies gone from the bags.
local posting
-- A post below the vendor price waiting for its second click: { group, price, quantity, untilTime }.
local armed
-- How many to post of a row (by group), chosen with a right-click on its Post button, until the auction house closes.
local amounts = {}
local posted = {}
local warningMuted = false
local rebuildPending = false

-- The Sell tab's duration (1 to 3), which Blizzard keeps in a console variable; 8 hours until it is set.
local function Duration()
	local value = GetCVar(DURATION_CVAR)
	local index = tonumber(value)
	return DURATIONS[index] and index or 2
end

local function SetPosting(p)
	posting = p
	ns.posting = p
end

-- How many auctions of a multi post are up, by whichever sign of them got furthest.
local function Up(p)
	return math.max(p.created, p.progress, p.gone)
end

local function VendorPrice(itemID)
	local price = select(11, C_Item.GetItemInfo(itemID))
	return price and price > 0 and price or nil
end

-- How many of the row one post can take: a trade good as one listing, copies of an item as an auction each
-- (Blizzard's sell frame offers the same, up to GetAvailablePostCount).
local function Available(row)
	local count = C_AuctionHouse.GetAvailablePostCount(row.location)
	if not count or count < 1 then
		return row.commodity and row.count or 1
	end
	-- The row counts copies with the same link, so it never posts one with another suffix at this price.
	return row.commodity and count or math.min(count, row.count)
end

-- How many a click posts: all of them with `all` (a Ctrl-click), else the amount chosen with a right-click, else
-- every trade good you carry or one copy of anything else.
local function Quantity(row, all)
	local available = Available(row)
	if all then
		return available
	end
	local chosen = amounts[row.group]
	if chosen then
		return math.min(chosen, available)
	end
	return row.commodity and available or 1
end

local function Deposit(row, duration, quantity)
	if row.commodity then
		return C_AuctionHouse.CalculateCommodityDeposit(row.itemID, duration, quantity)
	end
	return C_AuctionHouse.CalculateItemDeposit(row.location, duration, quantity)
end

-- The unit price a click posts at and where it comes from: "listed", the cheapest listed now (your own included);
-- "above", the price above a few cheap listings; "seen", none listed now but a price kept from this house (with
-- when). `other` asks for the Shift-click's price: of the cheapest and the price above a few cheap listings, the one
-- the setting does not pick. Nil with "none" when there is no price at all; nil alone when the item's auctions were
-- not read lately.
local function PostPrice(row, other)
	local offer = ns.offers[row.key]
	if not ns.Fresh(offer) then
		return nil
	end
	if offer.lowest then
		if offer.thin and ns.db.postAboveFew ~= (other == true) then
			return offer.thin.price, "above"
		end
		return offer.lowest, "listed"
	end
	local price, seen = ns.LatestPrice(row.itemID)
	if price then
		return price, "seen", seen
	end
	return nil, "none"
end

-- The price the row shows: what a click posts at once read, else the one kept for this house.
local function ShownPrice(row)
	local offer = ns.offers[row.key]
	if ns.Fresh(offer) and offer.lowest then
		return (PostPrice(row))
	end
	return (ns.LatestPrice(row.itemID))
end

-- A few cheap listings under a jump in price, from the last read: what a click does about them (skips them, or
-- posts at their price with a warning), what a Shift-click does instead, and whether the warning applies.
local function ThinLines(row)
	local offer = ns.offers[row.key]
	local thin = ns.Fresh(offer) and offer.lowest and offer.thin
	if not thin then
		return nil
	end
	local few = string.format("%d listed at %s", thin.count, ns.Money(offer.lowest))
	if ns.db.postAboveFew then
		return "Skips the " .. few .. ": too few to set the price.",
			"Shift-click Post to post at " .. ns.Money(offer.lowest) .. " instead."
	end
	return ns.Orange("Only " .. few .. ", the rest from " .. ns.Money(thin.price) .. ": it may sell for more."),
		"Shift-click Post to post at " .. ns.Money(thin.price) .. " instead.",
		true
end

local function PostsLine(row, price, quantity)
	if quantity > 1 then
		return string.format("Posts %d at %s each (%s).", quantity, ns.Money(price), ns.Money(price * quantity))
	elseif row.count > 1 then
		return string.format("Posts one of your %d for %s.", row.count, ns.Money(price))
	end
	return "Posts it for " .. ns.Money(price) .. "."
end

local function Armed(row)
	return armed and armed.group == row.group and ns.Now() < armed.untilTime
end

-- The Post button's text, whether it can be clicked, and a shorter text for when the first does not fit; the
-- tooltip's lines go into `tip` when one is given.
local function State(row, tip)
	local p = posting
	if p and p.group == row.group then
		if p.state == "confirm" then
			if tip then
				tip[1] = CONFIRM_AUCTION_POSTING_TEXT
				tip[2] = ns.Orange("Click again to post it anyway.")
			end
			return ns.Orange("Confirm"), true
		end
		if p.multi then
			local up = Up(p)
			if tip then
				tip[1] = string.format("Posting %d of %d...", up, p.asked)
			end
			return string.format("%d/%d", up, p.asked), false
		end
		if tip then
			tip[1] = "Posting..."
		end
		return "...", false
	end
	if posted[row.group] then
		if tip then
			tip[1] = "Posted."
		end
		return ns.Green("Posted"), false
	end
	if p or ns.PurchaseInFlight() then
		if tip then
			tip[1] = "Waiting for the auction house to answer."
		end
		return "Post", false
	end
	local offer = ns.offers[row.key]
	if offer and ns.Waiting(offer) then
		if tip then
			tip[1] = "Reading the auctions..."
		end
		return "...", false
	end
	-- An amount chosen with a right-click shows on the button, as the Buy column's count does.
	local quantity = Quantity(row)
	local label = amounts[row.group] and string.format("Post (%d)", quantity) or "Post"
	local short = amounts[row.group] and string.format("(%d)", quantity) or nil
	local price, source, seen = PostPrice(row)
	if not price then
		if source == "none" then
			if tip then
				tip[1] = "None listed here, and no price seen."
				tip[2] = "Set your own in the Sell tab: right-click it in your bags."
			end
			return label, false, short
		end
		if tip then
			tip[1] = "Click to check the price first."
		end
		return label, true, short
	end
	local duration = Duration()
	local deposit = Deposit(row, duration, quantity)
	local note, other = ThinLines(row)
	if tip then
		tip[1] = PostsLine(row, price, quantity)
		tip[2] = note
			or source == "listed" and "The cheapest listed now."
			or ("None listed now: the last price seen here, " .. ns.Ago(GetServerTime() - seen) .. ".")
		tip[3] = DURATIONS[duration]
			.. (deposit and (", deposit " .. ns.Money(deposit)) or "")
			.. ". The Sell tab's duration sets how long."
	end
	if deposit and deposit > GetMoney() then
		if tip then
			tip[#tip + 1] = ns.Red("You don't have enough gold for the deposit.")
		end
		-- Left enabled for the right-click that chooses fewer; a click does nothing.
		if tip and quantity > 1 then
			tip[#tip + 1] = "Right-click Post to choose fewer."
		end
		return label, quantity > 1, short
	end
	if Armed(row) then
		if tip then
			tip[1] = PostsLine(row, armed.price, armed.quantity)
			tip[2] = ns.Orange("Click again to post it below what a vendor pays.")
		end
		return ns.Orange(ns.Money(armed.price)), true, ns.Orange("Confirm")
	end
	if tip and other then
		tip[#tip + 1] = other
	end
	local available = Available(row)
	if tip and available > 1 then
		tip[#tip + 1] = quantity < available
				and string.format("Right-click Post to choose how many, or Ctrl-click to post all %d.", available)
			or "Right-click Post to choose how many."
	end
	local vendor = VendorPrice(row.itemID)
	if vendor and price < vendor then
		if tip then
			tip[#tip + 1] = ns.Orange("A vendor pays more (" .. ns.Money(vendor) .. " each). Click twice to post.")
		end
		return ns.Orange(label), true, short and ns.Orange(short)
	end
	if tip then
		tip[#tip + 1] = ns.Green("Click to post.")
	end
	return label, true, short
end

---------------------------------------------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------------------------------------------

local tipLines = {}

-- The search a post is priced from: the cheapest listings the read found, each one item's price and how many.
local function AddListings(row)
	local offer = ns.offers[row.key]
	if not ns.Fresh(offer) or not offer.listings or #offer.listings == 0 then
		return
	end
	local gold = NORMAL_FONT_COLOR
	GameTooltip_AddBlankLineToTooltip(GameTooltip)
	GameTooltip:AddDoubleLine("Listed now", ns.Count(offer.listed), gold.r, gold.g, gold.b, gold.r, gold.g, gold.b)
	for _, listing in ipairs(offer.listings) do
		local count = ns.Count(listing.quantity)
		if listing.own == true then
			count = count .. " (yours)"
		elseif listing.own then
			count = count .. " (" .. ns.Count(listing.own) .. " yours)"
		end
		GameTooltip:AddDoubleLine(ns.Money(listing.price), count, 1, 1, 1, 1, 1, 1)
	end
end
ns.AddListings = AddListings

local function ShowPostTip(frame)
	if not frame.row then
		return
	end
	wipe(tipLines)
	State(frame.row, tipLines)
	GameTooltip:SetOwner(frame.Post, "ANCHOR_RIGHT")
	GameTooltip_SetTitle(GameTooltip, "Post")
	for _, line in ipairs(tipLines) do
		GameTooltip_AddNormalLine(GameTooltip, line, true)
	end
	AddListings(frame.row)
	GameTooltip:AddLine("Settings: /goingonce", 0.5, 0.5, 0.5)
	GameTooltip:Show()
end

-- The item's own tooltip, with the listings under it once the row is read.
local function ShowRowTip(frame)
	local row = frame.row
	GameTooltip:SetOwner(frame, "ANCHOR_RIGHT")
	GameTooltip:SetBagItem(row.bag, row.slotIndex)
	AddListings(row)
	local note, other = ThinLines(row)
	if note then
		GameTooltip_AddNormalLine(GameTooltip, note, true)
		GameTooltip_AddNormalLine(GameTooltip, other, true)
	end
	GameTooltip:Show()
end

local function UpdateRow(frame)
	local row = frame.row
	if not row then
		return
	end
	local price = ShownPrice(row)
	local text = price and ns.Money(price) or ""
	local warn = select(3, ThinLines(row))
	frame.Price:SetText(warn and ns.Orange(text) or text)
	local text, enabled, fallback = State(row)
	if text ~= frame.text or fallback ~= frame.fallback then
		frame.text, frame.fallback = text, fallback
		ns.SetLabel(frame.Post, text, fallback)
	end
	frame.Post:SetEnabled(enabled)
	-- What the mouse is on picks the tooltip, not who owns it: a player saw the row's tooltip keep the old price
	-- after a read (2026-12-10), which redrew it only while the row still owned it. The amount box keeps its own.
	if ns.AmountBoxShown() then
		return
	end
	if frame.Post:IsMouseMotionFocus() then
		ShowPostTip(frame)
	elseif frame:IsMouseMotionFocus() then
		ShowRowTip(frame)
	end
end

-- Who had the tooltip as a read came back for the row under the mouse, for the log.
local function TipHolder(frame)
	if not GameTooltip:IsShown() then
		return "hidden"
	end
	local owner = GameTooltip:GetOwner()
	if owner == frame then
		return "row"
	elseif owner == frame.Post then
		return "post"
	end
	return owner and (owner:GetDebugName() or "other") or "nobody"
end

function ns.RefreshSellKey(key)
	for frame in pairs(frames) do
		if frame.row and frame.row.key == key and frame:IsVisible() then
			if frame:IsMouseMotionFocus() or frame.Post:IsMouseMotionFocus() then
				ns.Log("sell tip", key, TipHolder(frame))
			end
			UpdateRow(frame)
		end
	end
end

function ns.RefreshSell()
	for frame in pairs(frames) do
		if frame.row and frame:IsVisible() then
			UpdateRow(frame)
		end
	end
end

local function RefreshGroup(group)
	for frame in pairs(frames) do
		if frame.row and frame.row.group == group and frame:IsVisible() then
			UpdateRow(frame)
		end
	end
end

local Rebuild, Carried

-- Copies that left the bags since the click went up: the one sign that does not hang on which events the server
-- sends for each auction.
local function CountGone(p)
	if p.carried then
		p.gone = math.max(p.gone, p.carried - Carried(p.link))
	end
end

local function MuteWarning()
	if not warningMuted then
		warningMuted = true
		AuctionHouseFrame:UnregisterEvent(WARNING_EVENT)
	end
end

-- Blizzard's frame registers for the warning once, on load, so it always goes back.
local function UnmuteWarning()
	if warningMuted then
		warningMuted = false
		AuctionHouseFrame:RegisterEvent(WARNING_EVENT)
	end
end

local function Done(p)
	if posting == p then
		SetPosting(nil)
	end
	UnmuteWarning()
	RefreshGroup(p.group)
	ns.ReleaseQueued()
end

local function Fail(p, message)
	ns.Log("post failed", p.key, message)
	Done(p)
	ns.Print(message)
end

local function Posted(p)
	ns.Log("posted", p.key, "x" .. p.quantity, "at", p.price)
	local offer = ns.offers[p.key]
	if offer then
		ns.Forget(offer)
	end
	local at = ns.Now()
	posted[p.group] = at
	C_Timer.After(POSTED_SECONDS, function()
		if posted[p.group] == at then
			posted[p.group] = nil
		end
		RefreshGroup(p.group)
	end)
	Done(p)
	-- A multi post that stopped partway always says so: the rest is still in the bags.
	if ns.db.announce or p.stopped then
		local item = ns.ItemText(p.row.itemKey, p.row.link)
		local duration = DURATIONS[p.duration]:lower()
		local text
		if p.quantity > 1 or p.stopped then
			text = string.format(
				"posted %s %s at %s each (%s), %s.",
				p.stopped and string.format("%d of %d", p.quantity, p.asked) or tostring(p.quantity),
				item,
				ns.Money(p.price),
				ns.Money(p.price * p.quantity),
				duration
			)
		else
			text = string.format("posted %s for %s, %s.", item, ns.Money(p.price), duration)
		end
		ns.Print(p.stopped and (text .. " " .. p.stopped) or text)
	end
end

-- The auction house stopped a multi post: what went up is posted, the rest stays in the bags.
local function Stopped(p, why, failure)
	local up = Up(p)
	if up == 0 then
		Fail(p, failure)
		return
	end
	ns.Log("post stopped", p.key, up, "of", p.asked)
	if up < p.asked then
		p.quantity = up
		p.stopped = why
	end
	Posted(p)
end

-- Gives up on the post if no answer has come `seconds` from now; a later call moves the deadline.
local function Await(p, seconds)
	local deadline = ns.Now() + seconds
	p.deadline = deadline
	C_Timer.After(seconds, function()
		if posting ~= p or p.deadline ~= deadline then
			return
		end
		local failure = "no answer from the auction house. Check your auctions before you post it again."
		if p.state == "confirm" then
			ns.Log("post not confirmed", p.key)
			Done(p)
		elseif p.multi then
			CountGone(p)
			Stopped(p, "The rest got no answer: check your auctions.", failure)
		else
			Fail(p, failure)
		end
	end)
end

-- Another sign that auctions of a multi post went up: it waits for the next one, or is done.
local function Progress(p)
	if Up(p) >= p.asked then
		Posted(p)
		return
	end
	Await(p, POST_SECONDS)
	RefreshGroup(p.group)
end

local function AskConfirm(p)
	p.state = "confirm"
	Await(p, CONFIRM_SECONDS)
	RefreshGroup(p.group)
end

local function Confirm(p)
	p.state = "posting"
	ns.Log("post confirmed", p.key)
	if p.commodity then
		C_AuctionHouse.ConfirmPostCommodity(p.location, p.duration, p.quantity, p.price)
	else
		C_AuctionHouse.ConfirmPostItem(p.location, p.duration, p.quantity, nil, p.price)
	end
	Await(p, POST_SECONDS)
	RefreshGroup(p.group)
end

local function Post(row, price, quantity)
	local location = row.location
	if not location:IsValid() or C_Item.GetItemID(location) ~= row.itemID then
		-- The bags changed under the list.
		Rebuild()
		return
	end
	quantity = math.min(quantity, Available(row))
	local p = {
		key = row.key,
		group = row.group,
		row = row,
		commodity = row.commodity,
		location = location,
		duration = Duration(),
		quantity = quantity,
		price = price,
		state = "posting",
	}
	if not row.commodity and quantity > 1 then
		p.multi, p.asked, p.link = true, quantity, row.link
		p.carried = row.link and Carried(row.link)
		p.created, p.progress, p.gone = 0, 0, 0
	end
	SetPosting(p)
	MuteWarning()
	ns.Log("post", p.key, "x" .. p.quantity, "at", price, "duration", p.duration)
	local needsConfirmation
	if p.commodity then
		needsConfirmation = C_AuctionHouse.PostCommodity(location, p.duration, p.quantity, price)
	else
		needsConfirmation = C_AuctionHouse.PostItem(location, p.duration, p.quantity, nil, price)
	end
	if needsConfirmation then
		AskConfirm(p)
	else
		Await(p, POST_SECONDS)
		RefreshGroup(p.group)
	end
end

-- A right-click: the amount box, as the Buy column's. The amount stays on the row until the auction house closes.
local function AskPostAmount(frame)
	local row = frame.row
	local available = Available(row)
	ns.OpenAmountBox(
		frame.Post,
		Quantity(row),
		"How many to post",
		string.format("Type an amount and press Enter, then click Post. You have %d.", available),
		function(amount)
			-- What a click posts anyway (every trade good, one copy of anything else) is not kept.
			local keep = row.commodity and amount < available or not row.commodity and amount > 1
			amounts[row.group] = keep and amount or nil
		end,
		function()
			RefreshGroup(row.group)
			if frame.row == row and frame.Post:IsVisible() and frame.Post:IsMouseOver() then
				ShowPostTip(frame)
			end
		end
	)
end

local function OnPostClick(frame, mouseButton)
	local row = frame.row
	if not row then
		return
	end
	if mouseButton == "RightButton" then
		AskPostAmount(frame)
		return
	end
	local p = posting
	if p then
		if p.group == row.group and p.state == "confirm" then
			Confirm(p)
		end
		return
	end
	if ns.PurchaseInFlight() then
		return
	end
	local offer = ns.Offer(row.itemKey, row.commodity)
	if not ns.Fresh(offer) then
		if not ns.Waiting(offer) then
			ns.Send(offer)
		end
		return
	end
	local price = PostPrice(row, IsShiftKeyDown())
	if not price then
		return
	end
	local quantity = Quantity(row, IsControlKeyDown())
	local deposit = Deposit(row, Duration(), quantity)
	if deposit and deposit > GetMoney() then
		return
	end
	-- The second click posts what the button shows, whichever click armed it.
	if Armed(row) then
		price, quantity = armed.price, armed.quantity
		armed = nil
		Post(row, price, quantity)
		return
	end
	local vendor = VendorPrice(row.itemID)
	if vendor and price < vendor then
		local mine =
			{ group = row.group, price = price, quantity = quantity, untilTime = ns.Now() + ns.CONFIRM_SECONDS }
		armed = mine
		C_Timer.After(ns.CONFIRM_SECONDS, function()
			if armed == mine then
				armed = nil
				RefreshGroup(row.group)
			end
		end)
		RefreshGroup(row.group)
		return
	end
	armed = nil
	Post(row, price, quantity)
end

-- The row frame's children, made the first time the list shows it; the list hands frames from row to row.
local function BuildRow(frame)
	-- Use the auction list's row artwork. Only Post acts on a click in this list.
	frame:SetScript("OnClick", nil)

	local icon = frame:CreateTexture(nil, "ARTWORK")
	icon:SetSize(14, 14)
	icon:SetPoint("LEFT", 6, 0)
	frame.Icon = icon
	local border = frame:CreateTexture(nil, "OVERLAY")
	border:SetAtlas("auctionhouse-itemicon-small-border")
	border:SetSize(16, 16)
	border:SetPoint("CENTER", icon)

	local post = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	post:SetSize(POST_WIDTH, POST_HEIGHT)
	post:SetPoint("RIGHT", -2, 0)
	post:SetNormalFontObject(GameFontNormalSmall)
	post:SetHighlightFontObject(GameFontHighlightSmall)
	post:SetDisabledFontObject(GameFontDisableSmall)
	post:SetMotionScriptsWhileDisabled(true)
	post:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	post:SetScript("OnClick", function(_, mouseButton)
		OnPostClick(frame, mouseButton)
	end)
	post:SetScript("OnEnter", function()
		frame.HighlightTexture:Show()
		if frame.slot then
			ns.Rest(frame.slot, ns.REST_BUTTON)
		end
		ShowPostTip(frame)
	end)
	post:SetScript("OnLeave", function()
		frame.HighlightTexture:Hide()
		if frame.slot then
			ns.Unhover(frame.slot)
		end
		GameTooltip_Hide()
	end)
	post:SetScript("OnHide", function()
		if frame.slot then
			ns.Unhover(frame.slot)
		end
	end)
	frame.Post = post

	local price = frame:CreateFontString(nil, "OVERLAY", "PriceFontWhite")
	price:SetPoint("RIGHT", post, "LEFT", -6, 0)
	price:SetJustifyH("RIGHT")
	frame.Price = price

	local name = frame:CreateFontString(nil, "OVERLAY", "Number14FontWhite")
	name:SetPoint("LEFT", icon, "RIGHT", 4, -1)
	name:SetPoint("RIGHT", price, "LEFT", -6, 0)
	name:SetJustifyH("LEFT")
	name:SetWordWrap(false)
	frame.Name = name

	frame:SetScript("OnEnter", function()
		local row = frame.row
		if not row then
			return
		end
		frame.HighlightTexture:Show()
		ns.Rest(frame.slot, ns.REST_ROW)
		ShowRowTip(frame)
	end)
	frame:SetScript("OnLeave", function()
		frame.HighlightTexture:Hide()
		if frame.slot then
			ns.Unhover(frame.slot)
		end
		GameTooltip_Hide()
	end)
	frame:SetScript("OnHide", function()
		frame.HighlightTexture:Hide()
	end)
	frames[frame] = true
end

local function InitRow(frame, row)
	if not frame.Post then
		BuildRow(frame)
	end
	frame.row = row
	frame.text, frame.fallback = nil, nil
	frame.slot = {
		rowData = { itemKey = row.itemKey, totalQuantity = row.count, minPrice = 0 },
		key = row.key,
		button = frame.Post,
		Commodity = function()
			return row.commodity
		end,
	}
	frame.Icon:SetTexture(row.icon)
	frame.Name:SetText(row.name .. (row.count > 1 and (" x" .. row.count) or ""))
	UpdateRow(frame)
end

---------------------------------------------------------------------------------------------------------------
-- Bags
---------------------------------------------------------------------------------------------------------------

local function NewRow(info, location, bag, slotIndex, commodity)
	local itemKey = C_AuctionHouse.GetItemKeyFromItem(location)
	local link = info.hyperlink
	local name = link and link:match("%[(.-)%]") or C_Item.GetItemNameByID(info.itemID) or ("item " .. info.itemID)
	local quality = ColorManager.GetColorDataForItemQuality(info.quality)
	local displayName = name
	if quality then
		displayName = quality.color:WrapTextInColorCode(name)
	elseif link then
		local color = link:match("^(|c%x%x%x%x%x%x%x%x)")
		if color then
			displayName = color .. name .. "|r"
		end
	end
	return {
		itemID = info.itemID,
		itemKey = itemKey,
		key = ns.KeyOf(itemKey),
		-- Copies of a trade good are one row; anything else by its link, so a random suffix gets a row of its own.
		group = commodity and ("c" .. info.itemID) or (link or ns.KeyOf(itemKey)),
		commodity = commodity,
		location = location,
		bag = bag,
		slotIndex = slotIndex,
		count = info.stackCount or 1,
		link = link,
		icon = info.iconFileID,
		name = displayName,
		plainName = name,
	}
end

-- What the auction house takes from your bags, one row per trade good and per distinct item; `waiting` when an
-- item's data is still loading and the list needs another look.
local function Gather()
	local list, groups, waiting = {}, {}, false
	-- By index through the reagent bag (5): NUM_BAG_SLOTS leaves it out, and so may NUM_TOTAL_EQUIPPED_BAG_SLOTS.
	for bag = Enum.BagIndex.Backpack, Enum.BagIndex.ReagentBag do
		for slotIndex = 1, C_Container.GetContainerNumSlots(bag) do
			local info = C_Container.GetContainerItemInfo(bag, slotIndex)
			if info and info.itemID and not (ns.db.hideJunk and info.quality == Enum.ItemQuality.Poor) then
				local location = ItemLocation:CreateFromBagAndSlot(bag, slotIndex)
				if C_AuctionHouse.IsSellItemValid(location, false) then
					local status = C_AuctionHouse.GetItemCommodityStatus(location)
					if status == Enum.ItemCommodityStatus.Unknown then
						waiting = true
						C_Item.RequestLoadItemDataByID(info.itemID)
					else
						local commodity = status == Enum.ItemCommodityStatus.Commodity
						local row = NewRow(info, location, bag, slotIndex, commodity)
						local held = groups[row.group]
						if held then
							held.count = held.count + row.count
						else
							groups[row.group] = row
							list[#list + 1] = row
						end
					end
				end
			end
		end
	end
	return list, waiting
end

-- How many copies of an item, by its link, are in the bags now.
function Carried(link)
	local n = 0
	for bag = Enum.BagIndex.Backpack, Enum.BagIndex.ReagentBag do
		for slotIndex = 1, C_Container.GetContainerNumSlots(bag) do
			local info = C_Container.GetContainerItemInfo(bag, slotIndex)
			if info and info.hyperlink == link then
				n = n + (info.stackCount or 1)
			end
		end
	end
	return n
end

local function ScheduleRebuild(delay)
	if rebuildPending then
		return
	end
	rebuildPending = true
	C_Timer.After(delay or 0.2, function()
		rebuildPending = false
		Rebuild()
	end)
end

-- A setting may change what the list holds.
function ns.RebuildSell()
	ScheduleRebuild(0)
end

function Rebuild()
	if not panel or not panel:IsShown() then
		return
	end
	local list, waiting = Gather()
	for _, row in ipairs(list) do
		local value = ranks[row.group]
		if not value then
			value = (ShownPrice(row) or 0) * row.count
			ranks[row.group] = value
		end
		row.value = value
	end
	-- Sorted here only: a row does not move under the mouse when its price comes in.
	table.sort(list, function(a, b)
		if a.value ~= b.value then
			return a.value > b.value
		end
		if a.plainName ~= b.plainName then
			return a.plainName < b.plainName
		end
		-- Copies of one name that differ (an enchant, a maker) would otherwise swap places from sort to sort.
		return a.group < b.group
	end)
	rows = list
	scrollBox:SetDataProvider(CreateDataProvider(rows), ScrollBoxConstants.RetainScrollPosition)
	empty:SetShown(#rows == 0)
	if waiting then
		ScheduleRebuild(1)
	end
end

---------------------------------------------------------------------------------------------------------------
-- The panel
---------------------------------------------------------------------------------------------------------------

local function UpdateHint()
	hint:SetText(
		string.format(
			"Rest the mouse on an item for its price, then click Post to list it at that price, for %s.",
			DURATIONS[Duration()]:lower()
		)
	)
end

local function SellTabShown()
	local frame = AuctionHouseFrame
	return (frame.ItemSellFrame and frame.ItemSellFrame:IsShown())
		or (frame.CommoditiesSellFrame and frame.CommoditiesSellFrame:IsShown())
end

function ns.UpdateSellShown()
	if not panel then
		return
	end
	local show = ns.db.sellList and AuctionHouseFrame:IsShown() and SellTabShown()
	if show and not panel:IsShown() then
		panel:Show()
		UpdateHint()
		wipe(ranks)
		Rebuild()
	elseif not show and panel:IsShown() then
		panel:Hide()
	end
end

function ns.SellShown()
	return panel ~= nil and panel:IsVisible()
end

-- Whether the auction house shows its Sell tab, with or without the Post list.
function ns.SellTabOpen()
	return AuctionHouseFrame ~= nil and AuctionHouseFrame:IsShown() and SellTabShown() or false
end

-- Blizzard swaps its item and trade good sell frames as the item changes: one hides as the other shows.
local function SellFrameChanged()
	C_Timer.After(0, function()
		ns.UpdateSellShown()
		ns.SellTabChanged()
	end)
end

-- Keep both left corners attached to the auction house while the right edge follows the mouse.
local function SetPanelWidth(width)
	local left, right = panel:GetLeft(), UIParent:GetRight()
	if left and right then
		local screenRight = right * UIParent:GetEffectiveScale() / panel:GetEffectiveScale()
		width = math.min(width, math.floor(screenRight - left))
	end
	width = math.max(MIN_PANEL_WIDTH, math.floor(width + 0.5))
	if width ~= panel:GetWidth() then
		panel:SetWidth(width)
	end
end

local function SetUpResizeGrip()
	local grip = CreateFrame("Button", nil, panel)
	panel.ResizeGrip = grip
	grip:SetPoint("TOPRIGHT", 6, 0)
	grip:SetPoint("BOTTOMRIGHT", 6, 0)
	grip:SetWidth(14)
	grip:RegisterForDrag("LeftButton")
	local texturePath = "Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-"
	grip:SetNormalTexture(texturePath .. "Up")
	grip:SetHighlightTexture(texturePath .. "Highlight")
	grip:SetPushedTexture(texturePath .. "Down")
	for _, texture in ipairs({ grip:GetNormalTexture(), grip:GetHighlightTexture(), grip:GetPushedTexture() }) do
		texture:ClearAllPoints()
		texture:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -1, 1)
		texture:SetSize(13, 13)
	end
	local handle = grip:CreateTexture(nil, "OVERLAY")
	handle:SetAtlas("lootroll-resizehandle", true)
	handle:SetPoint("CENTER")
	SetClampedTextureRotation(handle, 270)

	local startX, startWidth
	local function resize()
		SetPanelWidth(startWidth + (GetCursorPosition() - startX) / panel:GetEffectiveScale())
	end
	local function stop(self)
		if startX then
			if self:IsVisible() then
				resize()
			end
			self:SetScript("OnUpdate", nil)
			startX = nil
			ns.db.sellPanelWidth = panel:GetWidth()
		end
	end
	grip:SetScript("OnDragStart", function(self)
		startX, startWidth = GetCursorPosition(), panel:GetWidth()
		self:SetScript("OnUpdate", resize)
	end)
	grip:SetScript("OnDragStop", stop)
	grip:SetScript("OnHide", stop)

	local function restoreWidth()
		SetPanelWidth(tonumber(ns.db.sellPanelWidth) or MIN_PANEL_WIDTH)
	end
	panel:HookScript("OnShow", restoreWidth)
	panel:RegisterEvent("DISPLAY_SIZE_CHANGED")
	panel:RegisterEvent("UI_SCALE_CHANGED")
	panel:HookScript("OnEvent", function(self)
		if self:IsVisible() then
			restoreWidth()
		end
	end)
end

function ns.SetUpSell()
	if panel then
		return
	end
	panel = CreateFrame("Frame", "GoingOnceSellList", AuctionHouseFrame, "DefaultPanelTemplate")
	panel:SetWidth(MIN_PANEL_WIDTH)
	panel:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", PANEL_GAP, 0)
	panel:SetPoint("BOTTOMLEFT", AuctionHouseFrame, "BOTTOMRIGHT", PANEL_GAP, 0)
	panel:SetTitle("Sell from your bags")
	panel:EnableMouse(true)
	panel:Hide()
	SetUpResizeGrip()

	hint = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	hint:SetPoint("TOPLEFT", 12, -30)
	hint:SetPoint("RIGHT", -10, 0)
	hint:SetJustifyH("LEFT")

	local inset = CreateFrame("Frame", nil, panel, "InsetFrameTemplate")
	inset:SetPoint("LEFT", panel, "LEFT", 6, 0)
	inset.Bg:SetAtlas("auctionhouse-background-sell-right")
	inset.Bg:SetHorizTile(false)
	inset.Bg:SetVertTile(false)

	scrollBox = CreateFrame("Frame", nil, panel, "WowScrollBoxList")
	panel.ScrollBox = scrollBox
	scrollBox:SetPoint("LEFT", inset, "LEFT", 3, 0)
	local bar = CreateFrame("EventFrame", nil, panel, "MinimalScrollBar")
	-- Translate the built-in Sell list's right edge across to ours, including its scrollbar and footer.
	local native = AuctionHouseFrame.ItemSellList
	local function alignList(_, width)
		local dx = width + PANEL_GAP
		inset:SetPoint("TOPRIGHT", native.NineSlice, "TOPRIGHT", dx, 0)
		inset:SetPoint("BOTTOMRIGHT", native.NineSlice, "BOTTOMRIGHT", dx, 0)
		scrollBox:SetPoint("TOPRIGHT", native.ScrollBox, "TOPRIGHT", dx, 0)
		scrollBox:SetPoint("BOTTOMRIGHT", native.ScrollBox, "BOTTOMRIGHT", dx, 0)
		bar:SetPoint("TOP", native.ScrollBar, "TOP", dx, 0)
		bar:SetPoint("BOTTOM", native.ScrollBar, "BOTTOM", dx, 0)
	end
	alignList(panel, panel:GetWidth())
	panel:HookScript("OnSizeChanged", alignList)
	local view = CreateScrollBoxListLinearView()
	view:SetElementExtent(ROW_HEIGHT)
	view:SetElementInitializer("AuctionHouseItemListLineTemplate", InitRow)
	ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, bar, view)
	ScrollUtil.RegisterAlternateRowBehavior(scrollBox, function(frame, alternate)
		frame:GetNormalTexture():SetAtlas(alternate and "auctionhouse-rowstripe-1" or "auctionhouse-rowstripe-2")
	end)

	empty = panel:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	empty:SetPoint("TOPLEFT", scrollBox, "TOPLEFT", 4, -20)
	empty:SetPoint("TOPRIGHT", scrollBox, "TOPRIGHT", -4, -20)
	empty:SetText("Nothing in your bags can be sold here.")
	empty:Hide()

	for _, key in ipairs({ "ItemSellFrame", "CommoditiesSellFrame" }) do
		local frame = AuctionHouseFrame[key]
		if frame then
			frame:HookScript("OnShow", SellFrameChanged)
			frame:HookScript("OnHide", SellFrameChanged)
		end
	end
end

---------------------------------------------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------------------------------------------

-- An auction house error while a post is out answers the post: reads wait for it, and nothing else is in flight.
function ns.OnAuctionError(code)
	local p = posting
	if not p or p.state ~= "posting" then
		return
	end
	local failure = "the auction house refused that auction (" .. ns.ErrorText(code) .. "). Nothing was posted."
	if p.multi then
		Stopped(p, "The auction house refused the rest (" .. ns.ErrorText(code) .. ").", failure)
	else
		Fail(p, failure)
	end
end

local handlers = {}

function handlers.AUCTION_HOUSE_AUCTION_CREATED()
	local p = posting
	if p and p.state == "posting" then
		if p.multi then
			p.created = p.created + 1
			Progress(p)
		else
			Posted(p)
		end
	end
end

-- Blizzard's own sell frame shows these for any post of several copies of an item.
function handlers.AUCTION_MULTISELL_START(total)
	ns.Log("event multisell start", total)
end

function handlers.AUCTION_MULTISELL_UPDATE(created, total)
	ns.Log("event multisell", created, total)
	local p = posting
	if p and p.multi and p.state == "posting" then
		p.progress = created
		Progress(p)
	end
end

function handlers.AUCTION_MULTISELL_FAILURE()
	ns.Log("event multisell failed")
	local p = posting
	if p and p.multi and p.state == "posting" then
		Stopped(p, "The auction house stopped there.", "the auction house took none of them. Nothing was posted.")
	end
end

function handlers.AUCTION_HOUSE_POST_WARNING()
	local p = posting
	if p and p.state == "posting" then
		AskConfirm(p)
	end
end

function handlers.AUCTION_HOUSE_POST_ERROR()
	local p = posting
	if not p then
		return
	end
	local failure = "the auction house takes no auctions right now. Nothing was posted."
	if p.multi then
		Stopped(p, "The auction house takes no more auctions right now.", failure)
	else
		Fail(p, failure)
	end
end

function handlers.BAG_UPDATE_DELAYED()
	local p = posting
	if p and p.multi and p.state == "posting" then
		CountGone(p)
		Progress(p)
	end
	if panel and panel:IsShown() then
		ScheduleRebuild()
	end
end

function handlers.CVAR_UPDATE(name)
	if name == DURATION_CVAR and panel and panel:IsShown() then
		UpdateHint()
		ns.RefreshSell()
	end
end

function handlers.AUCTION_HOUSE_CLOSED()
	local p = posting
	if p then
		ns.Log("post left open", p.key)
		Done(p)
	end
	armed = nil
	wipe(posted)
	wipe(ranks)
	wipe(amounts)
	if panel then
		panel:Hide()
	end
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, event, ...)
	handlers[event](...)
end)
for event in pairs(handlers) do
	events:RegisterEvent(event)
end
