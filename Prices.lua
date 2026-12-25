-- Going Once: the auction prices of every house you visit, kept apart for each one (your faction's and the neutral
-- one), for item tooltips, the Post list and other addons.
--
-- A scan is an empty browse search paged to the end, as Auctionator's own scan is: one row per item with its cheapest
-- price and how many are listed, trade goods included. The server sends 500 rows a page, about two pages a second
-- (in game, 2026-12-07), so a busy house takes half a minute or more; the player goes first meanwhile (Ask). Forever's
-- full scan (ReplicateItems) is faster but not used: it misses part of the trade goods' auctions (8 to 70 percent of
-- an item's, AHDB found, which pages this same browse search after it) and every addon shares one every 15 minutes.
-- Every other browse search, and every read of the Buy column or Post list, updates the prices of what it shows.
--
-- The house comes from the auctioneer when it opens: faction auctioneers are Alliance or Horde, the neutral (goblin)
-- ones neither (AHDB). Forever's auction houses are per region and ruleset, so prices are kept per region, ruleset
-- and house: "us pvp Horde".
local _, ns = ...

-- After the auction house opens, so Blizzard's own first search (favorites) goes out first.
local SCAN_DELAY = 1
local SCAN_EVERY = 15 * 60
-- A browse search still unanswered when the scan would send its own is waited for this long at most: its answer,
-- coming after the scan's search went out, would pass for the scan's.
local OTHER_WAIT = 3
-- A page asked for and not answered is asked for again after this, up to PAGE_TRIES times.
local PAGE_WAIT = 5
local PAGE_TRIES = 3
-- 200,000 rows: more than any house holds, so a scan that never ends stops.
local SCAN_PAGES = 400
-- How often a scan held for the player looks again.
local PLAYER_CHECK = 0.2
local DAY = 86400
local KEEP_DAYS = 14
local FORGET_DAYS = 30
local TREND_DAYS = 7
-- Price changes within this are passed to other addons once.
local CHANGE_DELAY = 0.5
local STATUS_EVERY = 30
-- Another addon that scans on open: Going Once keeps what its scan finds instead of sending one of its own.
local SCANNERS = { "Auctionator", "AuctionDB" }

-- GoingOncePrices.houses[key] = { scanned, scannedItems, and per itemID: seen (server time), price (cheapest
-- unit price), listed (how many), day (the day of seen), low and most (that day's lowest price and most listed),
-- history (older days, "day,low,most day,low,most", oldest first) }.
local store
-- Region and ruleset, set at login: "us pvp".
local realm
-- The house of the open auction house, nil while it is closed.
local openHouse
-- Whether a search was sent since the auction house opened: then it does not scan on its own.
local searched = false
-- The scan in flight: { ours, house, items, rows, count, started, sent, answered, awaiting, askedAt, tries, held,
-- paused (by a click), sellOK (a click let it go on while the Sell tab is open) }.
local scan
-- A browse search other than a scan, recorded as it is answered.
local capture
-- Set while this file sends a scan's search, so the search hook can tell it from anyone else's.
local sendingScan = false
-- The last scan stopped before its end, while that house is open: { house, count }.
local stopped
local status, statusTicker
local listeners = {}
local changePending = false

local function Readable(value)
	if issecretvalue and issecretvalue(value) then
		return nil
	end
	return value
end

-- 3021 as "3,021".
local function Count(n)
	local text = tostring(math.floor(n)):reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (text:gsub("^,", ""))
end
ns.Count = Count

local function Ago(seconds)
	if seconds < 60 then
		return "just now"
	elseif seconds < 3600 then
		return string.format("%d min ago", math.floor(seconds / 60))
	elseif seconds < DAY then
		return string.format("%d h ago", math.floor(seconds / 3600))
	end
	local days = math.floor(seconds / DAY)
	return days == 1 and "a day ago" or string.format("%d days ago", days)
end
ns.Ago = Ago

local function HouseName(house)
	return house == "Neutral" and "neutral auction house" or (house .. " auction house")
end

local function Capital(text)
	return text:sub(1, 1):upper() .. text:sub(2)
end

---------------------------------------------------------------------------------------------------------------
-- Houses
---------------------------------------------------------------------------------------------------------------

-- Forever's rulesets are separate worlds with their own auction houses.
local RULESETS = { "RP", "PvP", "Hardcore" }

local function Ruleset()
	local active = {}
	for _, name in ipairs(RULESETS) do
		local rule = Enum.GameRule and Enum.GameRule[name .. "Ruleset"]
		if rule and C_GameRules and C_GameRules.IsGameRuleActive(rule) then
			active[#active + 1] = name:lower()
		end
	end
	return #active > 0 and table.concat(active, "-") or "normal"
end

local function Region()
	local region = Readable(GetCurrentRegionName and GetCurrentRegionName())
	region = type(region) == "string" and region:lower():gsub("[^a-z]", "") or ""
	return region ~= "" and region or "xx"
end

function ns.PlayerHouse()
	local faction = Readable(UnitFactionGroup("player"))
	return (faction == "Alliance" or faction == "Horde") and faction or "Neutral"
end

-- The house prices are given for when none is named: the open one, else your faction's.
function ns.ViewHouse()
	return openHouse or ns.PlayerHouse()
end

local function OpenedHouse()
	if not UnitExists("npc") then
		return ns.PlayerHouse()
	end
	local faction = UnitFactionGroup("npc")
	if issecretvalue and issecretvalue(faction) then
		return ns.PlayerHouse()
	end
	if faction == "Alliance" or faction == "Horde" then
		return faction
	end
	return "Neutral"
end

local function House(name, create)
	if not store or not realm or not name then
		return nil
	end
	local key = realm .. " " .. name
	local house = store.houses[key]
	if not house and create then
		house = { seen = {}, price = {}, listed = {}, day = {}, low = {}, most = {}, history = {} }
		store.houses[key] = house
	end
	return house
end

function ns.LoadPrices()
	if type(GoingOncePrices) ~= "table" then
		GoingOncePrices = { version = 2 }
	end
	store = GoingOncePrices
	store.houses = store.houses or {}
	-- Version 1, from test builds of 1.3.0 only, read a listing of several items as if its price were for all of them,
	-- so its day lows and history can hold a fraction of the price. They go, and each house scans again on its next
	-- visit, which replaces the latest prices too.
	if (store.version or 1) < 2 then
		for _, house in pairs(store.houses) do
			house.scanned = nil
			house.day, house.low, house.most, house.history = {}, {}, {}, {}
		end
		store.version = 2
	end
end

---------------------------------------------------------------------------------------------------------------
-- Prices
---------------------------------------------------------------------------------------------------------------

-- The days of `history` after `cutoff`, oldest first; nil when none is left.
local function Since(history, cutoff)
	local kept = {}
	for entry in history:gmatch("%S+") do
		local day = tonumber(entry:match("^(%d+),"))
		if day and day > cutoff then
			kept[#kept + 1] = entry
		end
	end
	return #kept > 0 and table.concat(kept, " ") or nil
end

-- One sighting of the item at the house: its cheapest unit price and how many are listed.
local function Observe(house, itemID, price, quantity, at)
	local today = math.floor(at / DAY)
	house.seen[itemID], house.price[itemID], house.listed[itemID] = at, price, quantity
	local day = house.day[itemID]
	if day == today then
		if price < house.low[itemID] then
			house.low[itemID] = price
		end
		if quantity > house.most[itemID] then
			house.most[itemID] = quantity
		end
		return
	end
	if day then
		local entry = day .. "," .. house.low[itemID] .. "," .. house.most[itemID]
		local history = house.history[itemID]
		house.history[itemID] = Since(history and (history .. " " .. entry) or entry, today - KEEP_DAYS)
	end
	house.day[itemID], house.low[itemID], house.most[itemID] = today, price, quantity
end

-- Items not seen for FORGET_DAYS go, so the saved prices only hold what still sells.
local function Prune(house, now)
	local cutoff, old = now - FORGET_DAYS * DAY, {}
	for itemID, seen in pairs(house.seen) do
		if seen < cutoff then
			old[#old + 1] = itemID
		end
	end
	for _, itemID in ipairs(old) do
		house.seen[itemID], house.price[itemID], house.listed[itemID] = nil, nil, nil
		house.day[itemID], house.low[itemID], house.most[itemID], house.history[itemID] = nil, nil, nil, nil
	end
end

local function Announce()
	changePending = false
	for _, callback in ipairs(listeners) do
		xpcall(callback, geterrorhandler())
	end
	ns.RefreshSell()
	ns.RefreshShopping()
end

local function Changed()
	if not changePending then
		changePending = true
		C_Timer.After(CHANGE_DELAY, Announce)
	end
end

-- The item's cheapest unit price at the house (yours when none is named, see ViewHouse), when it was seen (server
-- time) and how many were listed. Nil when it was never seen there.
function ns.LatestPrice(itemID, name)
	local house = House(name or ns.ViewHouse())
	local price = house and house.price[itemID]
	if price then
		return price, house.seen[itemID], house.listed[itemID]
	end
end

-- How the latest price compares with the usual one (the median of the lowest price of each earlier day in the last
-- TREND_DAYS, as a fraction), how many are listed now and on average, and over how many days. Nil until there are
-- three days.
function ns.Trend(itemID, name)
	local house = House(name)
	local price, current = house and house.price[itemID], house and house.day[itemID]
	if not price or not current then
		return nil
	end
	local lows, listed, days = {}, house.most[itemID], 1
	for day, low, most in (house.history[itemID] or ""):gmatch("(%d+),(%d+),(%d+)") do
		if tonumber(day) > current - TREND_DAYS then
			lows[#lows + 1] = tonumber(low)
			listed = listed + tonumber(most)
			days = days + 1
		end
	end
	if #lows < 2 then
		return nil
	end
	table.sort(lows)
	local usual = lows[math.floor((#lows + 1) / 2)]
	if usual <= 0 then
		return nil
	end
	return (price - usual) / usual, house.listed[itemID], listed / days, days
end

-- A read of the Buy column or Post list: the cheapest listed now, your own included. Gear with a random suffix is
-- left out: one suffix's price is not the item's.
function ns.RecordRead(offer)
	local house = House(openHouse, true)
	local key = offer.itemKey
	if not house or not offer.lowest or (not offer.commodity and (key.itemSuffix or 0) ~= 0) then
		return
	end
	Observe(house, key.itemID, offer.lowest, offer.listed or 0, GetServerTime())
	Changed()
end

-- Browse rows into a scan or search: one item can have a row for each suffix, so its price is the lowest of them
-- and its count their sum. A row answered twice (a page asked for again) counts once.
local function Take(target, results)
	local house = House(target.house or openHouse, true)
	if not house then
		return
	end
	local items, rows, touched = target.items, target.rows, {}
	for _, result in ipairs(results) do
		local itemKey, price = result.itemKey, result.minPrice
		if itemKey and (itemKey.battlePetSpeciesID or 0) == 0 and price and price > 0 then
			local rowKey = ns.KeyOf(itemKey)
			if not rows[rowKey] then
				rows[rowKey] = true
				target.rowCount = target.rowCount + 1
				local itemID = itemKey.itemID
				local item = items[itemID]
				if not item then
					item = { price, 0 }
					items[itemID] = item
					target.count = target.count + 1
				elseif price < item[1] then
					item[1] = price
				end
				item[2] = item[2] + (result.totalQuantity or 0)
				touched[itemID] = true
			end
		end
	end
	local at = GetServerTime()
	for itemID in pairs(touched) do
		local item = items[itemID]
		Observe(house, itemID, item[1], item[2], at)
	end
	-- A scan tells other addons once, when it ends.
	if next(touched) and target ~= scan then
		Changed()
	end
end

---------------------------------------------------------------------------------------------------------------
-- Scans
---------------------------------------------------------------------------------------------------------------

local UpdateStatus

function ns.Scanning()
	return scan ~= nil
end

-- The scan's search is out and its first answer not yet in.
function ns.ScanStarting()
	return scan ~= nil and scan.sent and not scan.answered or false
end

-- Whether our scan waits until the player lets it go on: they paused it with a click, or the Sell tab is open and
-- they have not clicked it on there. Blizzard's Create Auction button is disabled while any request is unanswered,
-- so a page out would keep it greyed out.
local function Paused(s)
	return s.ours and (s.paused or (ns.SellTabOpen() and not s.sellOK)) or false
end

local function OtherScanner()
	for _, name in ipairs(SCANNERS) do
		if C_AddOns.IsAddOnLoaded(name) then
			return name
		end
	end
end

-- An empty search with no sorts or filters: the whole house, as Auctionator's and AHDB's scans ask for it.
-- Blizzard's own searches always sort.
local function WholeHouse(query)
	return type(query) == "table"
		and (query.searchString or "") == ""
		and #(query.sorts or {}) == 0
		and #(query.filters or {}) == 0
		and #(query.itemClassFilters or {}) == 0
end

-- A scan or search to record. `sent`: its search went out (another's at once, the scan's own once it is asked).
-- count: items; rowCount: rows (one per item and suffix); pages: answers.
local function NewTarget(ours)
	return {
		ours = ours,
		house = openHouse,
		items = {},
		rows = {},
		count = 0,
		rowCount = 0,
		pages = 0,
		started = GetTime(),
		tries = 1,
		sent = not ours,
	}
end

local function FinishScan()
	local s = scan
	scan = nil
	stopped = nil
	local took = GetTime() - s.started
	local house = House(s.house, true)
	if house then
		house.scanned = GetServerTime()
		house.scannedItems = s.count
		house.scannedRows = s.rowCount
		Prune(house, house.scanned)
	end
	ns.Log(
		"scan done",
		s.house,
		s.count .. " items",
		s.rowCount .. " rows",
		s.pages .. " pages",
		string.format("%.1fs", took),
		s.ours and "ours" or "another addon's"
	)
	if s.ours and ns.db.announce then
		ns.Print(
			string.format(
				"%s prices updated: %s items in %d s.",
				Capital(HouseName(s.house)),
				Count(s.count),
				math.max(1, math.floor(took + 0.5))
			)
		)
	end
	UpdateStatus()
	Changed()
	ns.ReleaseQueued()
end

-- Ends the scan before its last page; what it found so far stays.
function ns.StopScan(reason)
	local s = scan
	if not s then
		return
	end
	scan = nil
	stopped = { house = s.house, count = s.count }
	ns.Log("scan stopped", reason, s.count)
	UpdateStatus()
	if s.count > 0 then
		Changed()
	end
	ns.ReleaseQueued()
end

-- Sends the scan's search, or asks for its next page.
local function Ask()
	local s = scan
	if Paused(s) then
		s.held = "paused"
		UpdateStatus()
		return
	end
	-- The browse refresh a read causes, or the answer to an earlier search (Blizzard's favorites as the auction house
	-- opens), could pass for the scan's first answer, so the scan's search waits them out. Reads wait for the scan,
	-- so none comes later.
	local wait = 0
	if not s.answered then
		wait = ns.REFRESH_WINDOW - (GetTime() - ns.LastReadAt())
		if capture and not capture.answered and GetTime() - capture.started < OTHER_WAIT then
			wait = math.max(wait, 0.25)
		end
	end
	if wait > 0 then
		s.held = "wait"
		C_Timer.After(wait, function()
			if scan == s and s.held == "wait" then
				Ask()
			end
		end)
		return
	end
	-- The player goes first: no page while they buy, post or read, and the scan picks up from the same page. The
	-- search itself, which the opening or a click asked for, waits only for a purchase or post: a search spoils an
	-- open quote.
	local busy
	if s.answered then
		busy = ns.PlayerBusy()
	else
		busy = ns.PurchaseInFlight() or ns.posting ~= nil
	end
	if busy then
		s.held = "player"
		if not s.checking then
			s.checking = true
			C_Timer.After(PLAYER_CHECK, function()
				s.checking = false
				if scan == s and s.held == "player" then
					Ask()
				end
			end)
		end
		return
	end
	if not C_AuctionHouse.IsThrottledMessageSystemReady() then
		s.held = "throttle"
		return
	end
	s.held = nil
	s.awaiting = true
	local askedAt = GetTime()
	s.askedAt = askedAt
	if s.answered then
		C_AuctionHouse.RequestMoreBrowseResults()
	else
		capture = nil
		s.sent = true
		sendingScan = true
		C_AuctionHouse.SendBrowseQuery({ searchString = "", sorts = {}, filters = {}, itemClassFilters = {} })
		sendingScan = false
	end
	C_Timer.After(PAGE_WAIT, function()
		if scan ~= s or not s.awaiting or s.askedAt ~= askedAt then
			return
		end
		s.awaiting = false
		if s.tries >= PAGE_TRIES then
			ns.StopScan("no answer")
		else
			s.tries = s.tries + 1
			ns.Log("scan asks again")
			Ask()
		end
	end)
end

-- After each answer: the next page, or the end.
local function Continue()
	local s = scan
	if not s or s.awaiting then
		return
	end
	if C_AuctionHouse.HasFullBrowseResults() then
		FinishScan()
		return
	end
	if s.pages >= SCAN_PAGES then
		ns.StopScan("too many pages")
		return
	end
	-- Another addon's scan asks for its own pages.
	if s.ours then
		Ask()
	end
	UpdateStatus()
end

function ns.StartScan(manual)
	if scan or not openHouse or ns.PurchaseInFlight() or ns.posting then
		return
	end
	stopped = nil
	scan = NewTarget(true)
	scan.sellOK = manual and ns.SellTabOpen() or nil
	ns.Log("scan", openHouse, manual and "click" or "on open")
	if not manual and not ns.db.scanTip then
		ns.db.scanTip = true
		ns.Print(
			string.format(
				"scanning the %s for prices. Hold Shift as you open it to skip; /goingonce turns it off.",
				HouseName(openHouse)
			)
		)
	end
	Ask()
	UpdateStatus()
end

-- A click on the status line: pauses our scan, lets a paused one go on (while the Sell tab is open too), or starts
-- one. Another addon's scan is not ours to pause.
local function ClickScan()
	local s = scan
	if not s then
		ns.StartScan(true)
		return
	end
	if not s.ours then
		return
	end
	if Paused(s) then
		s.paused = nil
		s.sellOK = ns.SellTabOpen() or nil
		ns.Log("scan goes on")
		-- Otherwise what holds it (a page out, the player, the throttle) asks again when it is done.
		if s.held == "paused" then
			Ask()
		end
	else
		s.paused = true
		ns.Log("scan paused")
	end
	UpdateStatus()
end

-- The Sell tab opened or closed. Closing it lets a scan it paused go on; one clicked on while it was open pauses
-- again the next time it opens.
function ns.SellTabChanged()
	local s = scan
	if not s then
		return
	end
	if not ns.SellTabOpen() then
		s.sellOK = nil
		-- Not as the whole auction house closes: the scan stops then.
		if s.held == "paused" and not Paused(s) and AuctionHouseFrame:IsShown() then
			Ask()
		end
	end
	UpdateStatus()
end

-- Any browse search: the scan's own, another addon's scan of the whole house (kept as a scan), or a search whose
-- rows are kept as they come. A search that is not the scan's own ends the scan.
function ns.OnBrowseQuery(name, query)
	if sendingScan then
		return
	end
	if name ~= "SearchForFavorites" then
		searched = true
	end
	if scan then
		ns.StopScan("another search")
	end
	-- Blizzard's favorites search goes out as its frame shows, which can be before AUCTION_HOUSE_SHOW reaches this
	-- file: the house is then the one about to be set.
	if name == "SendBrowseQuery" and WholeHouse(query) and openHouse then
		scan = NewTarget(false)
		ns.Log("scan by another addon", openHouse)
		UpdateStatus()
	else
		capture = NewTarget(false)
	end
end

-- added: the rows of a page asked for; nil for an answer (or a refresh) that holds every row so far.
function ns.OnBrowseResults(added)
	local target = scan and scan.sent and scan or capture
	if not target then
		return
	end
	local first = false
	if added then
		if not target.answered then
			return
		end
		Take(target, added)
	elseif not target.answered then
		target.answered = true
		first = true
		Take(target, C_AuctionHouse.GetBrowseResults())
	else
		-- A refresh after an item search: that item's read is kept already.
		return
	end
	target.pages = target.pages + 1
	if target == scan then
		scan.awaiting = false
		scan.tries = 1
		-- Reads held for the first answer go ahead of the next page.
		if first then
			ns.ReleaseQueued()
		end
		Continue()
	end
end

function ns.OnBrowseFailure()
	if scan then
		ns.StopScan("browse failure")
	end
	capture = nil
end

function ns.OnThrottleReady()
	if scan and scan.held == "throttle" then
		Ask()
	end
end

function ns.OnAuctionHouseShow()
	openHouse = OpenedHouse()
	searched = false
	stopped = nil
	ns.Log("house", openHouse)
	if status then
		UpdateStatus()
		if not statusTicker then
			statusTicker = C_Timer.NewTicker(STATUS_EVERY, UpdateStatus)
		end
	end
	if not ns.db.scanOnOpen or IsShiftKeyDown() or OtherScanner() then
		return
	end
	local house = House(openHouse)
	if house and house.scanned and GetServerTime() - house.scanned < SCAN_EVERY then
		return
	end
	local opened = openHouse
	C_Timer.After(SCAN_DELAY, function()
		if openHouse == opened and not searched then
			ns.StartScan(false)
		end
	end)
end

function ns.OnAuctionHouseClosed()
	if scan then
		ns.StopScan("closed")
	end
	openHouse = nil
	capture = nil
	stopped = nil
	if statusTicker then
		statusTicker:Cancel()
		statusTicker = nil
	end
end

---------------------------------------------------------------------------------------------------------------
-- Status line: under the list, right of your gold
---------------------------------------------------------------------------------------------------------------

-- How far the scan is. Rows come at a steady pace, so the last full scan's rows tell it as a share.
local function Progress(s)
	local last = House(s.house)
	local total = last and last.scannedRows
	if total and total > 0 then
		return string.format("%d%%", math.min(99, math.floor(s.rowCount * 100 / total)))
	end
	return Count(s.count) .. " items"
end

local function StatusText()
	if not openHouse then
		return ""
	end
	local name = HouseName(openHouse)
	local s = scan
	if s and not s.ours then
		return string.format("Scanning the %s: %s", name, Progress(s))
	elseif s and Paused(s) then
		-- Without the house's name, so the Sell tab's reason fits the line.
		local at = s.rowCount > 0 and (" at " .. Progress(s)) or ""
		return string.format("Scan paused%s%s. Click to go on.", at, s.paused and "" or " while you sell")
	elseif s then
		return string.format("Scanning the %s: %s. Click to pause.", name, Progress(s))
	end
	if stopped and stopped.house == openHouse then
		return string.format("Scan of the %s stopped at %s items. Click to scan again.", name, Count(stopped.count))
	end
	local house = House(openHouse)
	if house and house.scanned then
		return string.format(
			"%s prices: %s items, %s",
			Capital(name),
			Count(house.scannedItems or 0),
			Ago(GetServerTime() - house.scanned)
		)
	end
	return string.format("No prices from the %s yet. Click to scan.", name)
end

function UpdateStatus()
	if status then
		status.Text:SetText(StatusText())
	end
end

local function ShowStatusTip()
	GameTooltip:SetOwner(status, "ANCHOR_TOP")
	GameTooltip_SetTitle(GameTooltip, "Auction prices")
	GameTooltip_AddNormalLine(
		GameTooltip,
		"Every item's cheapest price and how many are listed, kept for each auction house apart. Item tooltips and the Post list show them.",
		true
	)
	local other = OtherScanner()
	if other then
		GameTooltip_AddNormalLine(
			GameTooltip,
			other .. " is loaded: Going Once keeps the prices its scans find instead of scanning on its own.",
			true
		)
	elseif ns.db.scanOnOpen then
		GameTooltip_AddNormalLine(
			GameTooltip,
			"Scans when the auction house opens, at most every 15 minutes for each house. Hold Shift as you open it to skip.",
			true
		)
	else
		GameTooltip_AddNormalLine(GameTooltip, "Scans only when you click here: the scan on open is off.", true)
	end
	if not other then
		GameTooltip_AddNormalLine(
			GameTooltip,
			"The auction house sends its list 500 rows at a time, so a scan takes a while. It waits while you buy, and pauses while the Sell tab is open, so posting never waits for it.",
			true
		)
	end
	local s = scan
	if not s then
		GameTooltip_AddNormalLine(GameTooltip, ns.Green("Click to scan now."))
	elseif s.ours and Paused(s) then
		GameTooltip_AddNormalLine(GameTooltip, ns.Green("Click to go on with the scan."))
	elseif s.ours then
		GameTooltip_AddNormalLine(GameTooltip, ns.Green("Click to pause the scan."))
	end
	GameTooltip:AddLine("Settings: /goingonce", 0.5, 0.5, 0.5)
	GameTooltip:Show()
end

function ns.SetUpStatus()
	if status then
		return
	end
	status = CreateFrame("Button", "GoingOnceScanStatus", AuctionHouseFrame)
	status:SetSize(420, 20)
	status:SetPoint("LEFT", AuctionHouseFrame.MoneyFrameBorder, "RIGHT", 12, 0)
	local text = status:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	text:SetPoint("LEFT")
	text:SetPoint("RIGHT")
	text:SetJustifyH("LEFT")
	text:SetWordWrap(false)
	status.Text = text
	status:SetScript("OnClick", function()
		ClickScan()
		if GameTooltip:IsOwned(status) then
			ShowStatusTip()
		end
	end)
	status:SetScript("OnEnter", function()
		text:SetFontObject(GameFontHighlightSmall)
		ShowStatusTip()
	end)
	status:SetScript("OnLeave", function()
		text:SetFontObject(GameFontNormalSmall)
		GameTooltip_Hide()
	end)
	UpdateStatus()
end

function ns.SettingsChanged()
	UpdateStatus()
	ns.UpdateSellShown()
	ns.RebuildSell()
	ns.RecipeSettingsChanged()
end

---------------------------------------------------------------------------------------------------------------
-- Prices for other addons
---------------------------------------------------------------------------------------------------------------

local function ItemID(item)
	if type(item) == "number" then
		return item
	elseif type(item) == "string" then
		return tonumber(item:match("item:(%d+)"))
	end
end

local HOUSES = { Alliance = true, Horde = true, Neutral = true }

-- GoingOnceAPI.GetPrice(item, house): item is an itemID or link, house "Alliance", "Horde" or "Neutral" (nil: the
-- open auction house, else your faction's). Returns the cheapest unit price seen (copper), when (server time) and
-- how many were listed; nil when the item was never seen there.
-- GoingOnceAPI.RegisterCallback(callback): callback() runs after prices change (a scan, a search, a read).
GoingOnceAPI = {
	version = 1,
	GetPrice = function(item, house)
		if house ~= nil and not HOUSES[house] then
			error('GoingOnceAPI.GetPrice(item, house): house is "Alliance", "Horde", "Neutral" or nil', 2)
		end
		local itemID = ItemID(item)
		if itemID then
			return ns.LatestPrice(itemID, house)
		end
	end,
	GetHouse = function()
		return ns.ViewHouse()
	end,
	RegisterCallback = function(callback)
		if type(callback) ~= "function" then
			error("GoingOnceAPI.RegisterCallback(callback): callback is a function", 2)
		end
		listeners[#listeners + 1] = callback
	end,
}

-- Addons that price items with Auctionator's API (SkillUp Forever, DisenchantBuddy, Syndicator...) get these prices
-- while Auctionator itself is not installed: Auctionator loads first when it is (OptionalDeps), and then this is
-- left alone. Only the price calls are answered; shopping lists and searches are Auctionator's own, so those addons
-- find no list support and use their fallbacks.
if Auctionator == nil then
	local function Check(callerID, value, kind, usage)
		if type(callerID) ~= "string" or callerID == "" then
			error("Invalid callerID. Use the name of your add-on.", 3)
		end
		if type(value) ~= kind then
			error("Usage: Auctionator.API.v1." .. usage, 3)
		end
	end

	local function Price(itemID)
		return itemID and (ns.LatestPrice(itemID)) or nil
	end

	-- Whole days since the price was seen.
	local function Age(itemID)
		local _, seen = ns.LatestPrice(itemID)
		if itemID and seen then
			return math.floor(math.max(0, GetServerTime() - seen) / DAY)
		end
	end

	local v1 = {}
	function v1.GetAuctionPriceByItemID(callerID, itemID)
		Check(callerID, itemID, "number", "GetAuctionPriceByItemID(string, number)")
		return Price(itemID)
	end
	function v1.GetAuctionPriceByItemLink(callerID, itemLink)
		Check(callerID, itemLink, "string", "GetAuctionPriceByItemLink(string, string)")
		return Price(ItemID(itemLink))
	end
	function v1.GetAuctionAgeByItemID(callerID, itemID)
		Check(callerID, itemID, "number", "GetAuctionAgeByItemID(string, number)")
		return Age(itemID)
	end
	function v1.GetAuctionAgeByItemLink(callerID, itemLink)
		Check(callerID, itemLink, "string", "GetAuctionAgeByItemLink(string, string)")
		return Age(ItemID(itemLink))
	end
	function v1.IsAuctionDataExactByItemID(callerID, itemID)
		Check(callerID, itemID, "number", "IsAuctionDataExactByItemID(string, number)")
		return Price(itemID) ~= nil
	end
	function v1.IsAuctionDataExactByItemLink(callerID, itemLink)
		Check(callerID, itemLink, "string", "IsAuctionDataExactByItemLink(string, string)")
		return Price(ItemID(itemLink)) ~= nil
	end
	function v1.RegisterForDBUpdate(callerID, callback)
		Check(callerID, callback, "function", "RegisterForDBUpdate(string, function)")
		listeners[#listeners + 1] = callback
	end

	Auctionator = { API = { v1 = v1 } }
end

---------------------------------------------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function()
	realm = Region() .. " " .. Ruleset()
end)
