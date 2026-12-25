-- Going Once: the Shopping list on the auction house's Buy tab, off until its setting is turned on. It lies over
-- Blizzard's list of results, so it opens no window of its own: it shows as the tab opens while your tracked recipes
-- still need something from here, and any search you make takes its place. A button under the list brings it back.
--
-- Its rows are slots like the Buy column's (GoingOnce.lua): resting the mouse on one reads that item's auctions, and
-- a click buys the missing amount through the same purchase, in one go for a trade good. The list keeps its order
-- while it shows, so a click never lands on a row that has just moved up.
local _, ns = ...

local ROW_HEIGHT = 20
-- The columns right of the reagent's name, from the right edge: the Buy button, the cost, the price of one, have/need.
local BUY_WIDTH, COST_WIDTH, EACH_WIDTH, HAVE_WIDTH = 78, 110, 100, 80
local HEADER_OVERLAP = 2
local FOOTER_HEIGHT = 44

local view, scrollBox, toggle, totalText, elsewhereText, emptyText
local ready = false
-- What the list shows: ns.Needs' reagents, each with the itemKey it is searched by and whether that is known yet; by
-- itemID as well.
local rows, byItem = {}, {}
-- What the recipes need from elsewhere: missing vendor goods and reagents no one can list.
local elsewhere = {}
local frames = {}
-- Whether the list has shown on its own since the auction house opened, and when it did.
local offered, offeredAt = false, -1
local lookAgain = false

local function List()
	return AuctionHouseFrame.BrowseResultsFrame.ItemList
end

function ns.ShoppingShown()
	return view ~= nil and view:IsVisible()
end

-- The item key a reagent is listed under. A trade good is found by its ID alone; a single item is listed under its
-- item level too. Until the game has the item's info, its row waits.
local function ItemKey(itemID)
	local itemKey = C_AuctionHouse.MakeItemKey(itemID)
	local info = C_AuctionHouse.GetItemKeyInfo(itemKey)
	if info and not info.isCommodity then
		local level = select(4, C_Item.GetItemInfo(itemID))
		if not level then
			return itemKey, false
		end
		itemKey = C_AuctionHouse.MakeItemKey(itemID, level)
		ns.kinds[ns.KeyOf(itemKey)] = false
	end
	return itemKey, info ~= nil
end

-- What the missing amount costs, and one of them: from the row's read, else from the last price seen here (about, for
-- the cheapest is only sure for the first). Nil and "none" when the read found nothing for sale.
local function Price(row)
	if row.missing == 0 then
		return nil
	end
	local offer = ns.offers[ns.KeyOf(row.itemKey)]
	if offer and ns.Fresh(offer) then
		if offer.state == "none" then
			return nil, "none"
		end
		local amount = row.missing
		if offer.commodity then
			amount = offer.full and math.min(amount, offer.available) or amount
		end
		local total, enough = (offer.commodity and ns.Estimate or ns.EstimateGear)(offer, amount)
		if enough and amount > 0 then
			return total, total / amount, true
		elseif offer.price then
			return offer.price * amount, offer.price
		end
	end
	local price = ns.LatestPrice(row.itemID)
	if price then
		return price * row.missing, price
	end
end

---------------------------------------------------------------------------------------------------------------
-- What to show
---------------------------------------------------------------------------------------------------------------

-- Brings the rows up to date. `fresh` starts the list over with only what is missing; else a row that is done stays
-- in its place, and a reagent newly needed goes to the end. Whether the rows themselves changed.
local function Gather(fresh)
	local changed = fresh or false
	if fresh then
		rows, byItem = {}, {}
	end
	elsewhere = {}
	local needed = {}
	for _, need in ipairs(ns.Needs()) do
		local why = ns.Elsewhere(need.itemID)
		if why then
			if need.missing > 0 then
				elsewhere[#elsewhere + 1] = { why = why, need = need }
			end
		else
			needed[need.itemID] = true
			local row = byItem[need.itemID]
			if row then
				for key, value in pairs(need) do
					row[key] = value
				end
			elseif need.missing > 0 then
				rows[#rows + 1], byItem[need.itemID] = need, need
				row, changed = need, true
			end
			if row and not row.known then
				row.itemKey, row.known = ItemKey(row.itemID)
			end
		end
	end
	-- A recipe no longer tracked takes its reagents with it.
	for i = #rows, 1, -1 do
		if not needed[rows[i].itemID] then
			byItem[rows[i].itemID] = nil
			table.remove(rows, i)
			changed = true
		end
	end
	return changed
end

local function MissingRows()
	local count = 0
	for _, row in ipairs(rows) do
		if row.missing > 0 then
			count = count + 1
		end
	end
	return count
end

local function ElsewhereText()
	local vendor, bound = {}, {}
	for _, entry in ipairs(elsewhere) do
		local need = entry.need
		local name = C_Item.GetItemNameByID(need.itemID) or ("item " .. need.itemID)
		local list = entry.why == "vendor" and vendor or bound
		list[#list + 1] = need.missing .. " " .. name
	end
	local text = {}
	if #vendor > 0 then
		text[1] = "From a vendor: " .. table.concat(vendor, ", ") .. "."
	end
	if #bound > 0 then
		text[#text + 1] = "Never for sale: " .. table.concat(bound, ", ") .. "."
	end
	return table.concat(text, " ")
end

local function UpdateFooter()
	local total, unknown = 0, 0
	for _, row in ipairs(rows) do
		if row.missing > 0 then
			local cost = Price(row)
			if cost then
				total = total + cost
			else
				unknown = unknown + 1
			end
		end
	end
	local missing = MissingRows()
	if missing == 0 then
		totalText:SetText("")
	else
		local text = "Total: about " .. ns.Money(math.floor(total + 0.5))
		if unknown > 0 then
			text = text .. string.format(", and %d with no price", unknown)
		end
		totalText:SetText(text)
	end
	elsewhereText:SetText(ElsewhereText())
	emptyText:SetShown(#rows == 0)
end

local function UpdateToggle()
	local count = MissingRows()
	local shown = view ~= nil and view:IsShown()
	toggle:SetShown(ns.db.shoppingList and (shown or count > 0))
	toggle:SetText(shown and "Hide shopping list" or string.format("Shopping list (%d)", count))
end

---------------------------------------------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------------------------------------------

local function ShowRowTip(frame)
	local row = frame.row
	GameTooltip:SetOwner(frame, "ANCHOR_RIGHT")
	GameTooltip:SetItemByID(row.itemID)
	GameTooltip_AddBlankLineToTooltip(GameTooltip)
	for _, recipe in ipairs(row.recipes) do
		local name = recipe.crafts > 1 and (recipe.name .. " x" .. recipe.crafts) or recipe.name
		GameTooltip:AddDoubleLine("For " .. name, recipe.quantity, 1, 1, 1, 1, 1, 1)
	end
	local held = {}
	for _, place in ipairs({ { row.bags, "in your bags" }, { row.bank, "in the bank" }, { row.mail, "in the mail" } }) do
		if place[1] > 0 then
			held[#held + 1] = place[1] .. " " .. place[2]
		end
	end
	if #held > 0 then
		GameTooltip_AddNormalLine(GameTooltip, "You have " .. table.concat(held, ", ") .. ".", true)
	end
	if row.making > 0 then
		GameTooltip_AddNormalLine(GameTooltip, "You will make " .. row.making .. ".", true)
	end
	ns.AddListings(frame.slot)
	GameTooltip:Show()
end

local function UpdateRow(frame)
	local row, slot = frame.row, frame.slot
	if not row then
		return
	end
	local key = ns.KeyOf(row.itemKey)
	if slot.key ~= key then
		slot.key = key
		slot.rowData = { itemKey = row.itemKey, totalQuantity = 1, minPrice = 0 }
	end
	slot.need = row.missing
	slot.rowData.minPrice = ns.LatestPrice(row.itemID) or 0
	local name = C_Item.GetItemNameByID(row.itemID)
	if not name then
		C_Item.RequestLoadItemDataByID(row.itemID)
		lookAgain = true
	end
	local quality = ColorManager.GetColorDataForItemQuality(C_Item.GetItemQualityByID(row.itemID) or 1)
	name = name or "Loading..."
	frame.Icon:SetTexture(C_Item.GetItemIconByID(row.itemID))
	frame.Name:SetText(quality and quality.color:WrapTextInColorCode(name) or name)
	local have = math.min(row.have, row.need) .. "/" .. row.need
	frame.Have:SetText(row.missing == 0 and ns.Green(have) or have)
	local cost, each, read = Price(row)
	if each == "none" then
		frame.Each:SetText("")
		frame.Cost:SetText(ns.Orange("None listed"))
	else
		frame.Each:SetText(each and ns.Money(math.floor(each + 0.5)) or "")
		-- Dim until a read: the last price seen, for the cheapest one.
		local text = cost and ns.Money(math.floor(cost + 0.5)) or row.missing > 0 and "No price yet" or ""
		frame.Cost:SetText(text)
		frame.Cost:SetAlpha(read and 1 or 0.6)
		frame.Each:SetAlpha(read and 1 or 0.6)
	end
	slot:Update()
	if frame:IsMouseMotionFocus() then
		ShowRowTip(frame)
	end
end

local function BuildRow(frame)
	-- The auction list's own row artwork; only the button acts on a click.
	frame:SetScript("OnClick", nil)

	local icon = frame:CreateTexture(nil, "ARTWORK")
	icon:SetSize(14, 14)
	icon:SetPoint("LEFT", 6, 0)
	frame.Icon = icon
	local border = frame:CreateTexture(nil, "OVERLAY")
	border:SetAtlas("auctionhouse-itemicon-small-border")
	border:SetSize(16, 16)
	border:SetPoint("CENTER", icon)

	local slot = ns.NewSlot(frame, frame)
	slot.button:SetPoint("RIGHT", -4, 0)
	frame.slot, frame.Buy = slot, slot.button

	local right = BUY_WIDTH
	local function Column(name, width, font)
		local text = frame:CreateFontString(nil, "OVERLAY", font)
		text:SetPoint("RIGHT", frame, "RIGHT", -(right + 8), 0)
		text:SetWidth(width - 12)
		text:SetJustifyH("RIGHT")
		text:SetWordWrap(false)
		right = right + width
		frame[name] = text
		return text
	end
	Column("Cost", COST_WIDTH, "PriceFontWhite")
	Column("Each", EACH_WIDTH, "PriceFontWhite")
	Column("Have", HAVE_WIDTH, "Number14FontWhite")

	local name = frame:CreateFontString(nil, "OVERLAY", "Number14FontWhite")
	name:SetPoint("LEFT", icon, "RIGHT", 4, -1)
	name:SetPoint("RIGHT", frame.Have, "LEFT", -6, 0)
	name:SetJustifyH("LEFT")
	name:SetWordWrap(false)
	frame.Name = name

	frame:SetScript("OnEnter", function()
		frame.HighlightTexture:Show()
		ns.Rest(slot, ns.REST_ROW)
		ShowRowTip(frame)
	end)
	frame:SetScript("OnLeave", function()
		frame.HighlightTexture:Hide()
		ns.Unhover(slot)
		GameTooltip_Hide()
	end)
	frame:SetScript("OnHide", function()
		frame.HighlightTexture:Hide()
	end)
	frames[frame] = true
end

local function InitRow(frame, row)
	if not frame.slot then
		BuildRow(frame)
	end
	frame.row = row
	-- The button may still show another row's text.
	frame.slot.text, frame.slot.fallback, frame.slot.enabled = nil, nil, nil
	UpdateRow(frame)
end

local function UpdateRows()
	for frame in pairs(frames) do
		if frame:IsVisible() then
			UpdateRow(frame)
		end
	end
end

---------------------------------------------------------------------------------------------------------------
-- Showing and hiding
---------------------------------------------------------------------------------------------------------------

local function Draw(changed)
	if not view or not view:IsShown() then
		return
	end
	lookAgain = false
	if changed then
		scrollBox:SetDataProvider(CreateDataProvider(rows), ScrollBoxConstants.RetainScrollPosition)
	else
		UpdateRows()
	end
	UpdateFooter()
	if lookAgain then
		C_Timer.After(1, ns.RefreshShopping)
	end
end

-- Blizzard's list goes transparent rather than hidden, which leaves its own Lua alone; the view on top takes the mouse.
local function BuildView()
	local browse, list = AuctionHouseFrame.BrowseResultsFrame, List()
	view = CreateFrame("Frame", "GoingOnceShoppingList", browse)
	view:Hide()
	view:SetPoint("TOPLEFT", list)
	view:SetPoint("BOTTOMRIGHT", list)
	view:SetFrameLevel(list:GetFrameLevel() + 100)
	view:EnableMouse(true)
	view:EnableMouseWheel(true)
	view:SetScript("OnMouseWheel", function() end)
	view:SetScript("OnShow", function()
		list:SetAlpha(0)
	end)
	view:SetScript("OnHide", function()
		list:SetAlpha(1)
	end)

	local inset = CreateFrame("Frame", nil, view, "InsetFrameTemplate")
	inset:SetPoint("TOPLEFT", 0, -19)
	inset:SetPoint("BOTTOMRIGHT")
	inset.Bg:SetAtlas("auctionhouse-background-index")
	inset.Bg:SetHorizTile(false)
	inset.Bg:SetVertTile(false)

	-- Blizzard's column headers, right to left, as its list has them.
	local headers = CreateFrame("Frame", nil, view)
	headers:SetPoint("TOPLEFT", list.HeaderContainer)
	headers:SetPoint("BOTTOMRIGHT", list.HeaderContainer)
	local right = 0
	local function Header(text, width)
		local header = CreateFrame("Button", nil, headers, "AuctionHouseTableHeaderStringTemplate")
		header:Init({}, text)
		header:SetPoint("TOPRIGHT", -right, 0)
		header:SetPoint("BOTTOMRIGHT", -right, 0)
		if width then
			header:SetWidth(width + HEADER_OVERLAP)
			right = right + width
		else
			header:SetPoint("LEFT")
		end
	end
	Header("Buy", BUY_WIDTH)
	Header("Cost", COST_WIDTH)
	Header("Each", EACH_WIDTH)
	Header("Have", HAVE_WIDTH)
	Header("Reagent")

	scrollBox = CreateFrame("Frame", nil, view, "WowScrollBoxList")
	view.ScrollBox = scrollBox
	scrollBox:SetPoint("TOPLEFT", headers, "BOTTOMLEFT", 0, -6)
	scrollBox:SetPoint("RIGHT", headers)
	scrollBox:SetPoint("BOTTOM", view, "BOTTOM", 0, FOOTER_HEIGHT)
	local bar = CreateFrame("EventFrame", nil, view, "MinimalScrollBar")
	bar:SetPoint("TOPLEFT", scrollBox, "TOPRIGHT", 9, 0)
	bar:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", 9, 4)
	local linear = CreateScrollBoxListLinearView()
	linear:SetElementExtent(ROW_HEIGHT)
	linear:SetElementInitializer("AuctionHouseItemListLineTemplate", InitRow)
	ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, bar, linear)
	ScrollUtil.RegisterAlternateRowBehavior(scrollBox, function(frame, alternate)
		frame:GetNormalTexture():SetAtlas(alternate and "auctionhouse-rowstripe-1" or "auctionhouse-rowstripe-2")
	end)

	totalText = view:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	totalText:SetPoint("BOTTOMRIGHT", -34, 25)
	totalText:SetJustifyH("RIGHT")
	view.Total = totalText
	elsewhereText = view:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	elsewhereText:SetPoint("BOTTOMLEFT", 12, 8)
	elsewhereText:SetPoint("BOTTOMRIGHT", -34, 8)
	elsewhereText:SetJustifyH("LEFT")
	elsewhereText:SetWordWrap(false)
	view.Elsewhere = elsewhereText
	emptyText = view:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	emptyText:SetPoint("TOP", scrollBox, "TOP", 0, -45)
	emptyText:SetText("Nothing to buy here for your tracked recipes.")
	view.Empty = emptyText
end

local function Show()
	if not view then
		BuildView()
	end
	Gather(true)
	view:Show()
	Draw(true)
	UpdateToggle()
end

local function Hide()
	if view and view:IsShown() then
		view:Hide()
		Gather(true)
		UpdateToggle()
	end
end

-- The Buy tab opened: the list shows by itself once for each visit, when there is something to buy.
local function OnBuyTab()
	if not ns.db.shoppingList then
		return
	end
	if view and view:IsShown() then
		Draw(Gather())
	else
		Gather(true)
		if not offered and MissingRows() > 0 then
			offered, offeredAt = true, GetTime()
			Show()
		end
	end
	UpdateToggle()
end

-- Something the rows show changed: prices, bags, a purchase, or what is tracked.
function ns.RefreshShopping()
	if not ready or not AuctionHouseFrame.BrowseResultsFrame:IsVisible() then
		return
	end
	if not ns.db.shoppingList then
		Hide()
		toggle:Hide()
		return
	end
	if view and view:IsShown() then
		Draw(Gather())
	else
		Gather(true)
	end
	UpdateToggle()
end

-- One item's read or purchase changed: only its row is drawn again.
function ns.RefreshShoppingKey(key)
	if not ns.ShoppingShown() then
		return
	end
	for frame in pairs(frames) do
		if frame.slot.key == key and frame:IsVisible() then
			UpdateRow(frame)
			UpdateFooter()
		end
	end
end

-- Sets the list up on Blizzard's auction house the first time its setting is on.
function ns.SetUpShopping()
	if ready or not ns.db.shoppingList or not AuctionHouseFrame then
		return
	end
	ready = true
	local browse = AuctionHouseFrame.BrowseResultsFrame
	toggle = CreateFrame("Button", "GoingOnceShoppingToggle", browse, "UIPanelButtonTemplate")
	toggle:SetSize(150, 20)
	toggle:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "BOTTOMRIGHT", -8, 5)
	toggle:SetNormalFontObject(GameFontNormalSmall)
	toggle:SetHighlightFontObject(GameFontHighlightSmall)
	toggle:Hide()
	toggle:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		if view and view:IsShown() then
			Hide()
		else
			Show()
		end
	end)
	browse:HookScript("OnShow", OnBuyTab)
	-- A search the player makes, by the search bar or for favorites, takes the list's place. Blizzard's own favorites
	-- search as the auction house opens does not.
	hooksecurefunc(AuctionHouseFrame, "SendBrowseQuery", Hide)
	hooksecurefunc(AuctionHouseFrame, "QueryAll", function(_, context)
		if context == AuctionHouseSearchContext.AllFavorites and GetTime() ~= offeredAt then
			Hide()
		end
	end)
	local events = CreateFrame("Frame")
	events:RegisterEvent("AUCTION_HOUSE_CLOSED")
	events:RegisterEvent("ITEM_KEY_ITEM_INFO_RECEIVED")
	events:SetScript("OnEvent", function(_, event, itemID)
		if event == "AUCTION_HOUSE_CLOSED" then
			offered = false
			if view then
				view:Hide()
			end
		elseif byItem[itemID] and not byItem[itemID].known then
			ns.RefreshShopping()
		end
	end)
	if browse:IsVisible() then
		OnBuyTab()
	end
end
