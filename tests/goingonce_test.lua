-- Scenario tests for Going Once on forever_sim, the headless Forever client from cjber/forever-core, with
-- Blizzard's real auction house UI and a fake server (fake_ah.lua). Run with tests/run.sh, which sets FOREVER_SIM
-- and GOINGONCE_SIM_CACHE.
local here = debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./"
local SIM = assert(os.getenv("FOREVER_SIM"), "FOREVER_SIM is not set: run tests/run.sh")
local CACHE = assert(os.getenv("GOINGONCE_SIM_CACHE"), "GOINGONCE_SIM_CACHE is not set: run tests/run.sh")
-- The repository root holds the addon's TOC; GOINGONCE_ADDON_DIR runs the scenarios against another copy, such as the
-- installed one.
local ADDON_DIR = os.getenv("GOINGONCE_ADDON_DIR") or (here .. "..")

local Sim = dofile(SIM .. "sim.lua")
local Fake = dofile(here .. "fake_ah.lua")

local GOLD, SILVER = 10000, 100

local SPEC = {
	money = 100 * GOLD,
	items = {
		{
			itemID = 2001,
			name = "Test Sword",
			auctions = { { id = 101, buyout = 2 * GOLD }, { id = 102, buyout = 3 * GOLD } },
		},
		{
			itemID = 2002,
			name = "Test Helm",
			auctions = {
				{ id = 201, buyout = 1 * GOLD, own = true },
				{ id = 202, bid = 50 * SILVER },
				{ id = 203, buyout = 4 * GOLD },
			},
		},
		{ itemID = 2003, name = "Test Epic", auctions = { { id = 301, buyout = 60 * GOLD } } },
		{ itemID = 2004, name = "Test Ring", auctions = { { id = 401, buyout = 5 * GOLD, own = true } } },
		{ itemID = 2005, name = "Test Crown", auctions = { { id = 501, buyout = 500 * GOLD } } },
		{
			itemID = 2006,
			name = "Test Bag",
			auctions = { { id = 601, buyout = 1 * GOLD }, { id = 602, buyout = 1 * GOLD } },
		},
	},
	commodities = {
		{
			itemID = 2589,
			name = "Linen Cloth",
			tiers = { { unitPrice = 50, quantity = 10 }, { unitPrice = 60, quantity = 30 } },
		},
		{ itemID = 118, name = "Minor Healing Potion", tiers = { { unitPrice = 10 * SILVER, quantity = 5 } } },
	},
}

local function deepcopy(t)
	if type(t) ~= "table" then
		return t
	end
	local out = {}
	for k, v in pairs(t) do
		out[k] = deepcopy(v)
	end
	return out
end

-- Gaps in the sim that only Blizzard's auction house code reaches; the client does these itself.
local function patchSim(sim)
	local mt = getmetatable(sim.G) or {}
	local prev = mt.__index
	mt.__index = function(t, k)
		if type(k) == "string" and k:find(".", 1, true) then
			local v = t
			for part in k:gmatch("[^.]+") do
				if type(v) ~= "table" then
					return nil
				end
				v = v[part]
			end
			return v
		end
		if type(prev) == "function" then
			return prev(t, k)
		elseif prev then
			return prev[k]
		end
	end
	setmetatable(sim.G, mt)
	sim.impl["C_Item.GetItemClassInfo"] = function(classID)
		return "Class " .. tostring(classID)
	end
	sim.impl["C_Item.GetItemSubClassInfo"] = function(classID, subClassID)
		return "Subclass " .. tostring(classID) .. "." .. tostring(subClassID)
	end
	sim.impl["C_Item.GetItemInventorySlotInfo"] = function(slot)
		return "Slot " .. tostring(slot)
	end
	-- Native in the client; the sim's generated stub returns "", which blanks every colored label.
	local function hex(color)
		local r, g, b, a = color.r, color.g, color.b, color.a
		local function byte(v)
			return math.floor((v or 1) * 255 + 0.5)
		end
		return string.format("%02x%02x%02x%02x", byte(a), byte(r), byte(g), byte(b))
	end
	sim.impl["C_ColorUtil.WrapTextInColor"] = function(text, color)
		return "|c" .. hex(color) .. tostring(text) .. "|r"
	end
	sim.impl["C_ColorUtil.WrapTextInColorCode"] = function(text, colorHexString)
		return "|c" .. tostring(colorHexString) .. tostring(text) .. "|r"
	end
end

local Session = {}
Session.__index = Session

-- The auctioneer the auction house opens at: "Alliance" or "Horde" at a faction house, nil at the neutral one, whose
-- goblins belong to no faction (UnitFactionGroup gives nothing).
local function setAuctioneer(sim, faction)
	sim.world.units.npc = { name = "Auctioneer", faction = faction }
	if not sim.neutralPatched then
		sim.neutralPatched = true
		local factionOf = sim.impl.UnitFactionGroup
		sim.impl.UnitFactionGroup = function(unit)
			if unit == "npc" and sim.world.units.npc and sim.world.units.npc.faction == nil then
				return nil
			end
			return factionOf(unit)
		end
	end
end

-- A logged-in client at an open auction house that has searched once. opts.addon = false runs Blizzard alone;
-- opts.prepare(server) changes what the server holds before the client first asks. opts.auctioneer: the
-- auctioneer's faction ("Horde" by default; false for a neutral one). opts.noSearch leaves the browse list as it
-- opened, so a scan on open can run; opts.shift holds Shift as it opens; opts.stubs loads forever_sim stand-ins.
local function open(opts)
	opts = opts or {}
	-- GOINGONCE_BASELINE=1 runs a scenario on Blizzard's UI alone, to tell a sim gap from an addon fault.
	if os.getenv("GOINGONCE_BASELINE") == "1" then
		opts.addon = false
	end
	local sim = Sim.new({ cache = CACHE })
	patchSim(sim)
	for name, options in pairs(opts.stubs or {}) do
		sim:stub(name, options)
	end
	if opts.addon ~= false then
		sim:addon(ADDON_DIR)
	end
	local spec = deepcopy(SPEC)
	for k, v in pairs(opts.spec or {}) do
		spec[k] = deepcopy(v)
	end
	local server = Fake.install(sim, spec)
	if opts.prepare then
		opts.prepare(server)
	end
	sim:login({ savedVariables = opts.saved })
	sim:takeErrors()
	sim:loadBlizzard("Blizzard_AuctionHouseUI")
	server:tick(0.1)
	local G = sim.G
	local s = setmetatable({ sim = sim, server = server, G = G }, Session)
	s:openHouse(opts.auctioneer == nil and "Horde" or opts.auctioneer or nil, opts.shift)
	if not opts.noSearch then
		s:search()
	end
	return s
end

-- The auction house opening at an auctioneer, as the client does it: the event, then Blizzard's frame.
function Session:openHouse(faction, shift)
	setAuctioneer(self.sim, faction)
	self.sim.modifiers.shift = shift or nil
	self.server:fire("AUCTION_HOUSE_SHOW")
	self.sim:showPanel(self.G.AuctionHouseFrame)
	self.sim.modifiers.shift = nil
	self.server:tick(0.1)
end

function Session:closeHouse()
	self.sim.run(function()
		self.G.HideUIPanel(self.G.AuctionHouseFrame)
	end)
	self.server:fire("AUCTION_HOUSE_CLOSED")
	self.server:tick(0.2)
end

function Session:search()
	self.sim:click(self.G.AuctionHouseFrame.SearchBar.SearchButton)
	self.server:tick(0.3)
end

function Session:list()
	return self.G.AuctionHouseFrame.BrowseResultsFrame.ItemList
end

function Session:rows()
	local out = {}
	local frames = self:list().ScrollBox:GetFrames()
	for _, row in ipairs(frames) do
		if row.rowData then
			local shown = row
			if row:GetAlpha() == 0 then
				for _, child in ipairs({ row:GetParent():GetChildren() }) do
					if child.rowData and child:IsShown() and select(2, child:GetPoint(1)) == row then
						shown = child
						break
					end
				end
			end
			out[#out + 1] = shown
		end
	end
	return out
end

function Session:row(itemID)
	for _, row in ipairs(self:rows()) do
		if row.rowData.itemKey.itemID == itemID then
			return row
		end
	end
	error("no row for item " .. itemID, 2)
end

-- The row's Buy button: in the addon's column, anchored to the row.
function Session:button(itemID)
	local row = self:row(itemID)
	for _, child in ipairs({ self.G.GoingOnceColumn:GetChildren() }) do
		local _, relativeTo = child:GetPoint(1)
		if relativeTo == row and child:IsShown() then
			return child
		end
	end
	error("no Buy button for item " .. itemID, 2)
end

-- The button's text without color codes or money textures, e.g. "Buy", "4g", "11s".
function Session:label(itemID)
	local text = self:button(itemID):GetText() or ""
	text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
	text = text:gsub("|T[^|]*GoldIcon[^|]*|t", "g")
		:gsub("|T[^|]*SilverIcon[^|]*|t", "s")
		:gsub("|T[^|]*CopperIcon[^|]*|t", "c")
	return text
end

function Session:enabled(itemID)
	return self:button(itemID):IsEnabled()
end

function Session:hoverRow(itemID, wait)
	self.sim:hover(self:row(itemID))
	self.server:tick(wait or 0.4)
end

function Session:hoverButton(itemID, wait)
	self.sim:hover(self:button(itemID))
	self.server:tick(wait or 0.4)
end

function Session:click(itemID, mouseButton, wait)
	self.sim:click(self:button(itemID), mouseButton)
	self.server:tick(wait or 0.4)
end

-- Moves the mouse onto the frame and keeps it moving across it for `seconds`, as a sweep down the list does.
function Session:glide(frame, seconds)
	self.sim:hover(frame)
	for _ = 1, math.floor(seconds / 0.05 + 0.5) do
		self.sim.mouseX = (self.sim.mouseX or 0) + 8
		self.server:tick(0.05)
	end
end

-- Counts the rows Blizzard draws from here on: its table builder fills one for every row it lays out.
function Session:countRows()
	local count = { rows = 0 }
	local builder = self:list().tableBuilder
	self.sim.run(function()
		self.G.hooksecurefunc(builder, "AddRow", function()
			count.rows = count.rows + 1
		end)
	end)
	return count
end

-- Collects the red error lines flashed from here on, whoever flashes them.
function Session:watchErrors()
	local lines = {}
	self.sim.run(function()
		self.G.hooksecurefunc(self.G.UIErrorsFrame, "AddMessage", function(_, text)
			lines[#lines + 1] = text
		end)
	end)
	return lines
end

-- Color codes, links and money textures turned into plain text, e.g. "1g 50s 20c".
local function plain(line)
	line = line:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
	line = line:gsub("|T[^|]*GoldIcon[^|]*|t", "g"):gsub("|T[^|]*SilverIcon[^|]*|t", "s")
	line = line:gsub("|T[^|]*CopperIcon[^|]*|t", "c"):gsub("|H[^|]*|h", ""):gsub("|h", "")
	return line
end

-- Every chat line so far, as plain text.
function Session:chat()
	local lines = {}
	for _, line in ipairs(self.sim.chat) do
		lines[#lines + 1] = plain(line)
	end
	return table.concat(lines, " / ")
end

function Session:tooltip()
	local lines = {}
	local G = self.G
	for i = 1, G.GameTooltip:NumLines() do
		local fs = G["GameTooltipTextLeft" .. i]
		lines[#lines + 1] = plain(fs and fs:GetText() or "")
	end
	return table.concat(lines, " / ")
end

-- The tooltip's lines with their right-hand text: "Horde AH 1m, 40 listed = 50c / ...".
function Session:tooltipLines()
	local lines = {}
	local G = self.G
	for i = 1, G.GameTooltip:NumLines() do
		local left, right = G["GameTooltipTextLeft" .. i], G["GameTooltipTextRight" .. i]
		local line = plain(left and left:GetText() or "")
		local r = right and right:IsShown() and right:GetText()
		if r and r ~= "" then
			line = line .. " = " .. plain(r)
		end
		lines[#lines + 1] = line
	end
	return table.concat(lines, " / ")
end

-- The item tooltip, as any frame of the game or another addon shows it.
function Session:itemTooltip(itemID)
	self.sim.items[itemID] = self.sim.items[itemID] or { name = "Item " .. itemID }
	self.sim.run(function()
		self.G.GameTooltip:SetOwner(self.G.UIParent, "ANCHOR_NONE")
		self.G.GameTooltip:SetItemByID(itemID)
	end)
	return self:tooltipLines()
end

-- What /reload would save of the prices: the houses, by their key ("xx normal Horde").
function Session:prices()
	return (self.sim:savedState().GoingOncePrices or {}).houses or {}
end

-- The one house saved whose key ends with `name`.
function Session:house(name)
	for key, house in pairs(self:prices()) do
		if key:sub(-#name) == name then
			return house, key
		end
	end
end

function Session:status()
	return plain(self.G.GoingOnceScanStatus.Text:GetText() or "")
end

function Session:openSell()
	self.sim:click(self.G.AuctionHouseFrame.SellTab)
	self.server:tick(0.3)
end

-- The Post list's row for the item, as shown.
function Session:sellRow(itemID)
	for _, frame in ipairs(self:sellFrames()) do
		if frame.row and frame.row.itemID == itemID then
			return frame
		end
	end
	error("no Post row for item " .. itemID, 2)
end

-- The Post list's rows on screen, top to bottom.
function Session:sellFrames()
	local out = {}
	for _, frame in ipairs(self.G.GoingOnceSellList.ScrollBox:GetFrames()) do
		if frame.row and frame:IsShown() then
			out[#out + 1] = frame
		end
	end
	return out
end

-- The Post list's rows by name, top to bottom.
function Session:sellNames()
	local names = {}
	for _, frame in ipairs(self:sellFrames()) do
		names[#names + 1] = plain(frame.Name:GetText())
	end
	return table.concat(names, ", ")
end

function Session:postLabel(itemID)
	return plain(self:sellRow(itemID).Post:GetText() or "")
end

function Session:hoverPost(itemID, wait)
	self.sim:hover(self:sellRow(itemID).Post)
	self.server:tick(wait or 0.4)
end

function Session:clickPost(itemID, wait)
	self.sim:click(self:sellRow(itemID).Post)
	self.server:tick(wait or 0.4)
end

-- The amount box a right-click opened, which owns the tooltip.
function Session:amountBox()
	local box = self.G.GameTooltip:GetOwner()
	assert(box and box.SetNumeric, "no amount box shown")
	return box
end

function Session:pressEnter(box)
	self.sim:input(function()
		box:GetScript("OnEnterPressed")(box)
	end)
	self.server:tick(0.2)
end

-- Advances in small steps until `done` holds, for two seconds at most.
function Session:tickUntil(done)
	for _ = 1, 40 do
		if done() then
			return
		end
		self.server:tick(0.05)
	end
end

-- Errors the addon caused (in its code or in execution it tainted).
function Session:addonErrors()
	local out = {}
	for _, e in ipairs(self.sim:takeErrors()) do
		if e.taint == "GoingOnce" or tostring(e.message):find("GoingOnce", 1, true) then
			out[#out + 1] = e
		else
			self.otherErrors = self.otherErrors or {}
			self.otherErrors[#self.otherErrors + 1] = e
		end
	end
	return out
end

---------------------------------------------------------------------------------------------------------------
-- Runner
---------------------------------------------------------------------------------------------------------------

local tests = {}
local function test(name, fn)
	tests[#tests + 1] = { name = name, fn = fn }
end

local function eq(actual, expected, what)
	if actual ~= expected then
		error(string.format("%s: expected %s, got %s", what or "value", tostring(expected), tostring(actual)), 2)
	end
end

local function ok(value, what)
	if not value then
		error((what or "expected true") .. " was false", 2)
	end
end

local function noAddonErrors(s)
	local errors = s:addonErrors()
	if #errors > 0 then
		error("Going Once caused errors:\n" .. Sim.describe(errors), 2)
	end
end

---------------------------------------------------------------------------------------------------------------
-- Scenarios
---------------------------------------------------------------------------------------------------------------

test("the browse list gets a Buy column", function()
	local s = open()
	eq(#s:rows() > 0, true, "rows shown")
	eq(s:label(2001), "Buy", "sword label")
	ok(s:enabled(2001), "sword button enabled")
	noAddonErrors(s)
end)

test("Available sorts the displayed rows both ways and hands sorting back to Blizzard", function()
	local s = open()
	local available = s.G.GoingOnceAvailableHeader
	local function order()
		local ids = {}
		for _, row in ipairs(s:rows()) do
			ids[#ids + 1] = row.rowData.itemKey.itemID
		end
		return table.concat(ids, ",")
	end
	local function click(header)
		s.sim:click(header)
		s.server:tick(0.3)
	end
	local original = order()
	local price, name
	for native in s:list().tableBuilder:EnumerateHeaders() do
		if native.sortOrder == s.G.Enum.AuctionHouseSortOrder.Price then
			price = native
		elseif native.sortOrder == s.G.Enum.AuctionHouseSortOrder.Name then
			name = native
		end
	end
	local queries = s.server:count("SendBrowseQuery")
	ok(available:IsVisible() and available:IsEnabled(), "clickable Available header")
	local _, native = available:GetPoint()
	ok(
		not available.Left:IsShown() and not available.Middle:IsShown() and not available.Right:IsShown(),
		"one background"
	)
	eq(available:GetText() or "", "", "one label")
	eq(native:GetText(), s.G.AUCTION_HOUSE_BROWSE_HEADER_QUANTITY, "Blizzard draws the Available label")
	local highlight, reference = available:GetHighlightTexture(), name:GetHighlightTexture()
	ok(highlight and reference and reference:GetTexture(), "both enabled buttons have hover artwork")
	eq(highlight:GetParent(), available, "the button receiving the mouse owns its highlight")
	eq(highlight:GetTexture(), reference:GetTexture(), "the same blue highlight as Name")
	eq(highlight:GetBlendMode(), reference:GetBlendMode(), "the same blending as Name")
	eq(highlight:GetNumPoints(), reference:GetNumPoints(), "the same number of highlight anchors")
	for i = 1, reference:GetNumPoints() do
		local point, _, relative, x, y = reference:GetPoint(i)
		local other, _, otherRelative, dx, dy = highlight:GetPoint(i)
		eq(other, point, "highlight anchor")
		eq(otherRelative, relative, "highlight relative point")
		eq(dx, x, "highlight horizontal offset")
		eq(dy, y, "highlight vertical offset")
	end
	click(available)
	eq(order(), "2589,118,2002,2001,2006,2003,2004,2005", "most available first, ties in server order")
	ok(native.Arrow:IsShown() and not price.Arrow:IsShown(), "only Available has the native sort arrow")
	click(available)
	eq(order(), "2003,2004,2005,2001,2006,2002,118,2589", "fewest available first")
	eq(s.server:count("SendBrowseQuery"), queries, "sorting works without another query")
	click(price)
	eq(order(), original, "Blizzard displays the server order again")
	ok(price.Arrow:IsShown() and not native.Arrow:IsShown(), "the Price arrow is back")
	s.sim:click(s:row(2003))
	s.server:tick(0.3)
	eq(s.server:last("SendSearchQuery").taint, nil, "stock sorting returns row clicks to Blizzard")
	noAddonErrors(s)
end)

test("Available keeps the Buy button on the item shown", function()
	local s = open()
	s.sim:click(s.G.GoingOnceAvailableHeader)
	s.server:tick(0.1)
	s:hoverButton(2001)
	s:click(2001)
	eq(s.server:last("PlaceBid").args[1], 101, "bought the sword shown on the sorted row")
	noAddonErrors(s)
end)

test("Available merges new pages and refreshes into a rebuilt category layout", function()
	local s = open()
	local browse = s.G.AuctionHouseFrame.BrowseResultsFrame
	local header = s.G.GoingOnceAvailableHeader
	local results = s.server:browseResults()
	s.server.browse = { results[2], results[3] } -- sword (2), helm (3)
	s.server:fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
	s.sim:click(header)
	s.server:tick(0.1)
	eq(s:rows()[1].rowData.itemKey.itemID, 2002, "helm leads the first page")
	browse.pendingExtraColumnInfo = "Skill"
	browse.tableBuilderLayoutDirty = true
	s.server:fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { results[8] }) -- cloth (40)
	s.server:tick(0.1)
	eq(s:rows()[1].rowData.itemKey.itemID, 2589, "the new page is merged")
	local _, target = header:GetPoint()
	eq(target:GetText(), s.G.AUCTION_HOUSE_BROWSE_HEADER_QUANTITY, "still anchored to Available next to Skill")
	results[2].totalQuantity = 50
	s.server.browse = { results[2], results[3], results[8] }
	s.server:fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
	s.server:tick(0.1)
	eq(s:rows()[1].rowData.itemKey.itemID, 2001, "a same-size refresh with new quantities is sorted")
	s.sim:click(s:rows()[1])
	s.server:tick(0.3)
	local query = s.server:last("SendSearchQuery")
	eq(query.args[1].itemID, 2001, "Blizzard opened the sorted item")
	ok(s.G.AuctionHouseFrame.ItemBuyFrame:IsShown(), "the item view opened")
	noAddonErrors(s)
end)

-- The sim does not lay out the auction house frame's own size, so this checks anchors, not pixels; the column's
-- real widths are worked out from Blizzard's XML in the ops README.
test("the Buy buttons have their own column right of Blizzard's, with a header", function()
	local function x(frame, which)
		for i = 1, frame:GetNumPoints() do
			local point, _, _, offset = frame:GetPoint(i)
			if point == which then
				return offset
			end
		end
	end
	local plain = open({ addon = false })
	local plainList = plain:list()
	local boxRight, barLeft = x(plainList.ScrollBox, "RIGHT"), x(plainList.ScrollBar, "TOPLEFT")

	local s = open()
	local list, column = s:list(), s.G.GoingOnceColumn
	ok(column and column:IsVisible(), "column shown")
	ok(column:DoesClipChildren(), "it clips the buttons where the list scrolls")
	local width = x(column, "BOTTOMRIGHT")
	ok(width and width >= 70, "a button wide")
	eq(x(list.ScrollBox, "RIGHT"), boxRight - width, "Blizzard's scroll box, and so its table, a column narrower")
	eq(x(list.ScrollBar, "TOPLEFT"), barLeft + width, "the scroll bar where it was")
	local button = s:button(2001)
	eq(button:GetParent(), column, "the button is in the column")
	local point, relativeTo, relativePoint = button:GetPoint(1)
	eq(point .. ">" .. relativePoint, "LEFT>RIGHT", "right of its row")
	eq(relativeTo, s:row(2001), "level with its row")
	local header
	for _, child in ipairs({ list.HeaderContainer:GetChildren() }) do
		if child:IsShown() and child.GetText and child:GetText() == "Buy" then
			header = child
		end
	end
	ok(header, "the column has a Buy header")
	eq(header:IsEnabled(), false, "which does not sort")
	noAddonErrors(s)
end)

test("a row scrolled out of the list takes its button with it", function()
	local items = {}
	for i = 1, 40 do
		items[i] = { itemID = 3000 + i, name = "Filler " .. i, auctions = { { id = 9000 + i, buyout = 1 * GOLD + i } } }
	end
	local s = open({ spec = { items = items, commodities = {} } })
	local column = s.G.GoingOnceColumn
	local function shown()
		local n = 0
		for _, child in ipairs({ column:GetChildren() }) do
			if child:IsShown() then
				n = n + 1
			end
		end
		return n
	end
	local rows = #s:rows()
	eq(shown(), rows, "one button per row on screen")
	s.sim.run(function()
		s:list().ScrollBox:ScrollToEnd(true)
	end)
	s.server:tick(0.1)
	eq(shown(), #s:rows(), "still one per row after scrolling")
	s:button(3040)
	noAddonErrors(s)
end)

test("Blizzard's own row click runs untainted", function()
	local s = open()
	s.sim:click(s:row(2001))
	s.server:tick(0.3)
	local query = s.server:last("SendSearchQuery")
	ok(query, "Blizzard searched the item")
	eq(query.taint, nil, "the search came from untainted code")
	eq(s.G.AuctionHouseFrame.ItemBuyFrame:IsShown(), true, "item view open")
	noAddonErrors(s)
end)

test("hovering a gear row reads its auctions, one click buys the cheapest", function()
	local s = open()
	s:hoverRow(2001)
	eq(s.server:count("SendSearchQuery"), 1, "searches after hover")
	eq(s.server.lastSearch, "2001:0:0:0", "last search")
	s:hoverButton(2001)
	eq(s.server:count("SendSearchQuery"), 1, "no second search for a fresh read")
	ok(s:tooltip():find("Cheapest: ", 1, true), "tooltip names the cheapest: " .. s:tooltip())
	s:click(2001)
	local bid = s.server:last("PlaceBid")
	ok(bid, "PlaceBid called")
	eq(bid.args[1], 101, "auction bought")
	eq(bid.args[2], 2 * GOLD, "price paid")
	ok(bid.hardware, "PlaceBid came from the click")
	eq(s.server.money, 98 * GOLD, "money after")
	eq(s:label(2001), "Bought", "flash after buying")
	s.server:tick(2)
	-- the next cheapest is read again while the mouse stays on the button
	eq(s.server:count("SendSearchQuery"), 2, "re-read after buying")
	eq(s:label(2001), "Buy", "label after the flash")
	noAddonErrors(s)
end)

test("buying again at the same price takes one click each", function()
	local s = open()
	s:hoverButton(2006)
	s:click(2006)
	eq(s:label(2006), "Bought", "first")
	s.server:tick(0.8)
	eq(s:label(2006), "Buy", "next one ready when the flash ends")
	s:click(2006)
	eq(s.server:count("PlaceBid"), 2, "second bought on one click")
	eq(s.server.money, 98 * GOLD, "paid twice")
	noAddonErrors(s)
end)

test("a click before the read only starts the read", function()
	local s = open()
	s.sim:hover(s:button(2001))
	s.sim:click(s:button(2001))
	eq(s.server:count("PlaceBid"), 0, "no bid without an auction")
	eq(s:label(2001), "...", "reading")
	s.server:tick(0.4)
	eq(s:label(2001), "Buy", "ready")
	s:click(2001)
	eq(s.server:count("PlaceBid"), 1, "bought on the next click")
	noAddonErrors(s)
end)

test("gear is read again when another item was searched since", function()
	local s = open()
	s:hoverRow(2001)
	s:hoverRow(2003)
	eq(s.server.lastSearch, "2003:0:0:0", "last search moved")
	-- moving onto the sword's button reads the sword again before the click can buy
	s.sim:hover(s:button(2001))
	s.sim:click(s:button(2001))
	eq(s.server:count("PlaceBid"), 0, "no bid on an auction from an older search")
	s.server:tick(0.4)
	s:click(2001)
	eq(s.server:count("PlaceBid"), 1, "bought after the new read")
	eq(s.server:last("PlaceBid").args[1], 101, "auction")
	noAddonErrors(s)
end)

test("own and bid-only auctions are skipped; a higher price asks for a second click", function()
	local s = open()
	s:hoverButton(2002)
	eq(s:label(2002), "Buy", "label while the list shows a lower price")
	ok(s:tooltip():find("More than the list shows", 1, true), "warns: " .. s:tooltip())
	s:click(2002)
	eq(s.server:count("PlaceBid"), 0, "first click only arms")
	eq(s:label(2002), "4g", "confirm shows the price")
	s:click(2002)
	eq(s.server:count("PlaceBid"), 1, "second click buys")
	eq(s.server:last("PlaceBid").args[1], 203, "the cheapest auction that is not ours and has a buyout")
	noAddonErrors(s)
end)

test("an armed confirm runs out", function()
	local s = open()
	s:hoverButton(2002)
	s:click(2002)
	eq(s:label(2002), "4g", "armed")
	s.server:tick(9)
	eq(s:label(2002), "Buy", "disarmed")
	noAddonErrors(s)
end)

test("expensive gear asks for a second click", function()
	local s = open()
	s:hoverButton(2003)
	s:click(2003)
	eq(s.server:count("PlaceBid"), 0, "armed only")
	s:click(2003)
	eq(s.server:count("PlaceBid"), 1, "bought")
	noAddonErrors(s)
end)

test("the confirm limit can be turned off", function()
	local s = open({ saved = { GoingOnceDB = { confirmAbove = 0 } } })
	s:hoverButton(2003)
	s:click(2003)
	eq(s.server:count("PlaceBid"), 1, "one click")
	noAddonErrors(s)
end)

test("only your own auctions: disabled with the reason", function()
	local s = open()
	s:hoverButton(2004)
	ok(not s:enabled(2004), "disabled")
	ok(s:tooltip():find("Only your own auctions", 1, true), "reason: " .. s:tooltip())
	noAddonErrors(s)
end)

test("too expensive for your gold: disabled", function()
	local s = open()
	ok(not s:enabled(2005), "disabled before the read")
	s:hoverButton(2005)
	ok(not s:enabled(2005), "disabled after the read")
	ok(s:tooltip():find("enough gold", 1, true), "reason: " .. s:tooltip())
	noAddonErrors(s)
end)

test("a trade good at the listed price buys on one click", function()
	local s = open()
	s:hoverButton(118)
	eq(s:label(118), "Buy", "label")
	s:click(118)
	local start = s.server:last("StartCommoditiesPurchase")
	ok(start and start.hardware, "purchase started from the click")
	eq(start.args[2], 1, "amount")
	local confirm = s.server:last("ConfirmCommoditiesPurchase")
	ok(confirm, "confirmed without a second click")
	eq(s.server.money, 100 * GOLD - 10 * SILVER, "paid")
	eq(s:label(118), "Bought", "flash")
	noAddonErrors(s)
end)

test("a trade good above the listed price shows the total and waits for the click", function()
	local s = open()
	s:hoverButton(2589)
	s:click(2589, "RightButton")
	local box = s.G.GameTooltip:GetOwner()
	ok(box and box.SetNumeric, "amount box shown")
	box:SetText("20")
	s.sim:input(function()
		box:GetScript("OnEnterPressed")(box)
	end)
	s.server:tick(0.2)
	eq(s:label(2589), "Buy 20", "amount kept")
	s:hoverButton(2589)
	ok(s:tooltip():find("About ", 1, true), "estimate: " .. s:tooltip())
	s:click(2589)
	eq(s.server:count("ConfirmCommoditiesPurchase"), 0, "waits: 10 at 50c and 10 at 60c average above 50c")
	eq(s:label(2589), "11s", "button shows the total")
	ok(s:tooltip():find("More than the list shows", 1, true), "warns: " .. s:tooltip())
	s:click(2589)
	eq(s.server:count("ConfirmCommoditiesPurchase"), 1, "confirmed by the click")
	eq(s.server.money, 100 * GOLD - 1100, "paid the quote")
	eq(s.sim:savedState().GoingOnceDB.amounts[2589], 20, "amount saved")
	noAddonErrors(s)
end)

test("an unconfirmed quote is given back when it runs out", function()
	local s = open({ saved = { GoingOnceDB = { amounts = { [2589] = 20 } } } })
	s:hoverButton(2589)
	s:click(2589)
	eq(s:label(2589), "11s", "waiting for the click")
	s.server:tick(31)
	ok(s.server:count("CancelCommoditiesPurchase") >= 1, "quote given back")
	eq(s:label(2589), "Buy 20", "back to Buy")
	noAddonErrors(s)
end)

test("with auto confirm off, a trade good always asks", function()
	local s = open({ saved = { GoingOnceDB = { autoConfirm = false } } })
	s:hoverButton(118)
	s:click(118)
	eq(s.server:count("ConfirmCommoditiesPurchase"), 0, "asks")
	s:click(118)
	eq(s.server:count("ConfirmCommoditiesPurchase"), 1, "confirmed")
	noAddonErrors(s)
end)

for _, case in ipairs({
	{ how = "named, after the call", action = "C_AuctionHouse.ConfirmCommoditiesPurchase()" },
	-- As Forever reported a second PlaceBid from one click (2026-12-08).
	{ how = "as UNKNOWN(), inside the call", action = "UNKNOWN()", inside = true },
}) do
	test("a blocked auto confirm falls back to the Confirm click (" .. case.how .. ")", function()
		local s = open()
		-- the client refusing the confirm: the call is dropped and ADDON_ACTION_BLOCKED reports it
		s.sim.impl["C_AuctionHouse.ConfirmCommoditiesPurchase"] = function()
			if not s.sim.hardwareInput then
				if case.inside then
					s.sim.events.fire("ADDON_ACTION_BLOCKED", "GoingOnce", case.action)
				else
					s.sim.events.queue("ADDON_ACTION_BLOCKED", "GoingOnce", case.action)
				end
				return
			end
			s.server.money = s.server.money - 10 * SILVER
			s.server:after(function()
				s.server:fire("COMMODITY_PURCHASE_SUCCEEDED")
			end)
		end
		s:hoverButton(118)
		s:click(118)
		eq(s:label(118), "10s", "asks for the click instead")
		s:click(118)
		eq(s:label(118), "Bought", "bought with the click")
		eq(s.sim:savedState().GoingOnceDB.autoConfirm, false, "auto confirm turned off for good")
		noAddonErrors(s)
	end)
end

test("an automatic confirm with no answer is not sent twice", function()
	local s = open()
	-- a server that never answers the confirm
	s.sim.impl["C_AuctionHouse.ConfirmCommoditiesPurchase"] = function()
		s.server.calls[#s.server.calls + 1] = { name = "ConfirmCommoditiesPurchase", args = {} }
	end
	s:hoverButton(118)
	s:click(118, nil, 11)
	eq(s.server:count("ConfirmCommoditiesPurchase"), 1, "one confirm")
	ok(s:chat():find("no answer from the auction house", 1, true), "says so: " .. s:chat())
	eq(s:label(118), "Buy", "back to Buy")
	eq(s.sim:savedState().GoingOnceDB.autoConfirm, true, "auto confirm stays on")
	noAddonErrors(s)
end)

test("a row whose item info loads late is read once it arrives", function()
	local info
	local s = open({
		prepare = function(server)
			info = server.info[2001]
			server.info[2001] = nil
		end,
	})
	s:hoverButton(2001)
	eq(s.server:count("SendSearchQuery"), 0, "nothing to read yet")
	ok(not s:enabled(2001), "disabled while loading")
	s.server.info[2001] = info
	s.server:fire("ITEM_KEY_ITEM_INFO_RECEIVED", 2001)
	s.server:tick(0.4)
	eq(s.server:count("SendSearchQuery"), 1, "read once the info came")
	eq(s:label(2001), "Buy", "ready")
	noAddonErrors(s)
end)

test("the request limit queues the read", function()
	local s = open()
	s.server.throttleReady = false
	s:hoverRow(2001)
	eq(s.server:count("SendSearchQuery"), 0, "held back")
	eq(s:label(2001), "...", "waiting")
	s.server.throttleReady = true
	s.server:fire("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
	s.server:tick(0.3)
	eq(s.server:count("SendSearchQuery"), 1, "sent when ready")
	eq(s:label(2001), "Buy", "ready")
	noAddonErrors(s)
end)

test("results the client already holds are read without an event", function()
	local s = open({ spec = { silentRepeatSearch = true } })
	s:hoverRow(2001)
	s:hoverRow(2003)
	s:hoverRow(2001, 1.5)
	eq(s.server:count("SendSearchQuery"), 3, "read again")
	s:hoverButton(2001)
	s:click(2001)
	eq(s.server:count("PlaceBid"), 1, "bought from the cached results")
	noAddonErrors(s)
end)

-- Single items (forty unless said), enough to scroll.
local function fillers(count)
	local items = {}
	for i = 1, count or 40 do
		items[i] = { itemID = 3000 + i, name = "Filler " .. i, auctions = { { id = 9000 + i, buyout = 1 * GOLD + i } } }
	end
	return items
end

test("Available keeps the visible quantity and Buy button together when rows are recycled", function()
	local items = fillers(60)
	for i, item in ipairs(items) do
		item.auctions[1].quantity = i
	end
	local s = open({ spec = { items = items, commodities = {} } })
	-- The sim's number formatter returns an empty string. These quantities are all below 1,000.
	s.sim.impl.BreakUpLargeNumbers = tostring
	s.sim:click(s.G.GoingOnceAvailableHeader)
	local box = s:list().ScrollBox
	s.sim.run(function()
		box:ScrollToEnd(true)
	end)
	s.server:tick(0.3)
	local rows = s:rows()
	local last = rows[#rows]
	eq(last.rowData.itemKey.itemID, 3001, "the least available item is at the bottom")
	local native = select(2, last:GetPoint(1))
	for i, column in ipairs(s:list().tableBuilder:GetColumns()) do
		if column.pool:GetTemplate() == "AuctionHouseTableCellQuantityTemplate" then
			eq(last.cells[i].Text:GetText(), "1", "the visible quantity is for the sorted item")
			eq(select(2, last.cells[i]:GetPoint(1)), native.cells[i], "the quantity stays in its column")
		end
	end
	s:hoverButton(3001)
	s:click(3001)
	eq(s.server:last("PlaceBid").args[1], 9001, "the recycled button bought that item's auction")
	noAddonErrors(s)
end)

-- The list scrolled down a few rows; returns its scroll box and the offset.
local function scrolled(s)
	local box = s:list().ScrollBox
	s.sim.run(function()
		box:ScrollToOffset(200, true)
	end)
	s.server:tick(0.1)
	local offset = box:GetDerivedScrollOffset()
	ok(offset > 0, "scrolled down")
	return box, math.floor(offset + 0.5)
end

test("a refresh of the browse list keeps its scroll position", function()
	local s = open({ spec = { items = fillers(), commodities = {}, browseRefreshOnSearch = true } })
	local box, before = scrolled(s)
	-- An item search from Blizzard's own code or another addon: Blizzard redraws the list from the top.
	local key = s:rows()[3].rowData.itemKey
	s.sim.run(function()
		s.G.C_AuctionHouse.SendSearchQuery(key, {}, true)
	end)
	s.server:tick(0.5)
	eq(math.floor(box:GetDerivedScrollOffset() + 0.5), before, "scroll offset kept")
	s:search()
	eq(box:GetDerivedScrollOffset(), 0, "a new search starts at the top")
	noAddonErrors(s)
end)

-- In game (2026-11-18) a sweep down the list sent 40 searches in 23 seconds, and the server answers each with a
-- refresh of the browse results that makes Blizzard redraw every row.
test("sweeping the mouse down the list reads nothing until it rests", function()
	local s =
		open({ spec = { items = fillers(), commodities = {}, browseRefreshOnSearch = true, secondAnswer = 0.25 } })
	scrolled(s)
	local rows = s:rows()
	local drawn = s:countRows()
	for i = 1, 8 do
		s:glide(rows[i], 0.3)
	end
	eq(
		string.format("%d searches, %d rows redrawn", s.server:count("SendSearchQuery"), drawn.rows),
		"0 searches, 0 rows redrawn",
		"while the mouse moves"
	)
	s.server:tick(0.6)
	eq(s.server:count("SendSearchQuery"), 1, "one read where it stopped")
	noAddonErrors(s)
end)

test("sweeping down the Buy buttons reads nothing until the mouse rests", function()
	local s = open({ spec = { items = fillers(), commodities = {}, browseRefreshOnSearch = true } })
	local rows = s:rows()
	for i = 1, 8 do
		s:glide(s:button(rows[i].rowData.itemKey.itemID), 0.1)
	end
	eq(s.server:count("SendSearchQuery"), 0, "searches while the mouse moves")
	s.server:tick(0.3)
	eq(s.server:count("SendSearchQuery"), 1, "one read where it stopped")
	noAddonErrors(s)
end)

test("a hover read does not make Blizzard redraw the list", function()
	local s = open({
		spec = { items = fillers(), commodities = {}, browseRefreshOnSearch = true, browseRefreshDelay = 0.3 },
	})
	local box, before = scrolled(s)
	local drawn = s:countRows()
	local itemID = s:rows()[3].rowData.itemKey.itemID
	s:hoverButton(itemID, 1)
	eq(s.server:count("SendSearchQuery"), 1, "the hover searched")
	eq(s:label(itemID), "Buy", "and the read is ready")
	eq(drawn.rows, 0, "rows redrawn")
	eq(math.floor(box:GetDerivedScrollOffset() + 0.5), before, "scroll offset kept")
	noAddonErrors(s)
end)

test("the list scrolling under the mouse reads nothing until it stops", function()
	local s = open({ spec = { items = fillers(), commodities = {}, browseRefreshOnSearch = true } })
	local box = s:list().ScrollBox
	for step = 1, 6 do
		s.sim.run(function()
			box:ScrollToOffset(step * 20, true)
		end)
		-- the next row's button slides under the resting mouse (the sim only enters a frame the mouse was not on)
		s.sim:leave()
		s:hoverButton(s:rows()[2].rowData.itemKey.itemID, 0.1)
	end
	eq(s.server:count("SendSearchQuery"), 0, "searches while it scrolls")
	s.server:tick(0.5)
	eq(s.server:count("SendSearchQuery"), 1, "one read once it stopped")
	noAddonErrors(s)
end)

test("a new search shows its results right after a hover read", function()
	local s = open({ spec = { browseRefreshOnSearch = true, browseRefreshDelay = 0.3 } })
	s:hoverButton(2001, 0.2)
	eq(s.server:count("SendSearchQuery"), 1, "the hover searched")
	-- the sword sells out and the player searches again, before the read's refresh came
	s.server.items["2001:0:0:0"] = nil
	s:search()
	for _, row in ipairs(s:rows()) do
		ok(row.rowData.itemKey.itemID ~= 2001, "the sold-out sword is off the list")
	end
	ok(#s:rows() > 0, "the new results are shown")
	noAddonErrors(s)
end)

-- The read's refresh comes after the new search went out, and that search is answered late: the hover on the old
-- rows must not make the list deaf to the answer.
test("a slow search still shows its results when the mouse rests on an old row meanwhile", function()
	local s = open({ spec = { browseRefreshOnSearch = true, browseRefreshDelay = 0.5 } })
	s.server.browseAnswer = 1.5
	s:hoverButton(2001, 0.2)
	s.server.items["2001:0:0:0"] = nil
	s.sim:click(s.G.AuctionHouseFrame.SearchBar.SearchButton)
	s.server:tick(0.6)
	-- the old rows are back with the read's late refresh; the mouse rests on one
	local rows = s:rows()
	if #rows > 0 then
		s.sim:hover(rows[#rows])
	end
	s.server:tick(2)
	ok(#s:rows() > 0, "the new results are shown")
	for _, row in ipairs(s:rows()) do
		ok(row.rowData.itemKey.itemID ~= 2001, "the sold-out sword is off the list")
	end
	noAddonErrors(s)
end)

test("the list shows the next cheapest after a purchase", function()
	local s = open({ spec = { browseRefreshOnSearch = true } })
	s:hoverButton(2001)
	eq(s:row(2001).rowData.minPrice, 2 * GOLD, "the list's price before")
	s:click(2001)
	s.server:tick(2)
	eq(s.server:count("PlaceBid"), 1, "bought")
	eq(s:row(2001).rowData.minPrice, 3 * GOLD, "the list's price after")
	eq(s:label(2001), "Buy", "and the next one is ready")
	noAddonErrors(s)
end)

test("moving on right after a purchase still shows what is left", function()
	local s = open({ spec = { browseRefreshOnSearch = true, browseRefreshDelay = 0.5 } })
	s:hoverButton(2001, 3)
	s:click(2001, nil, 0.2)
	eq(s.server:count("PlaceBid"), 1, "bought")
	eq(s.server:count("SendSearchQuery"), 2, "and read again")
	-- the mouse rests on another row while that read's refresh is still on its way
	s:hoverButton(2003, 1.5)
	eq(s.server:count("SendSearchQuery"), 3, "the next row is read")
	eq(s:row(2001).rowData.minPrice, 3 * GOLD, "the list's price for what was bought")
	noAddonErrors(s)
end)

test("the list listens for refreshes again once a hover read has settled", function()
	local s = open({ spec = { browseRefreshOnSearch = true } })
	s:hoverButton(2001, 4)
	local drawn = s:countRows()
	s.server.items["2001:0:0:0"].auctions[1].buyout = 1 * GOLD
	s.server.browse = s.server:browseResults()
	s.server:fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
	s.server:tick(0.2)
	ok(drawn.rows > 0, "Blizzard redrew the list")
	eq(s:row(2001).rowData.minPrice, 1 * GOLD, "with the new price")
	-- Blizzard's frame was taken off the event and put back by Going Once; what it draws must still be its own.
	s.sim:click(s:row(2003))
	s.server:tick(0.3)
	local query = s.server:last("SendSearchQuery")
	eq(query.args[1].itemID, 2003, "Blizzard searched the row clicked")
	eq(query.taint, nil, "and its row click still runs untainted")
	eq(s.G.AuctionHouseFrame.ItemBuyFrame:IsShown(), true, "item view open")
	noAddonErrors(s)
end)

test("closing the auction house gives back a pending quote", function()
	local s = open({ saved = { GoingOnceDB = { amounts = { [2589] = 20 } } } })
	s:hoverButton(2589)
	s:click(2589)
	s.sim.run(function()
		s.G.HideUIPanel(s.G.AuctionHouseFrame)
	end)
	s.server:fire("AUCTION_HOUSE_CLOSED")
	s.server:tick(0.2)
	ok(s.server:count("CancelCommoditiesPurchase") >= 1, "quote given back")
	noAddonErrors(s)
end)

-- Blizzard's own buy windows stop short in the sim (its static popups cannot take a script on a font string, and
-- its money display reads 0, so the commodity dialog refuses every quote). So these compare a run without Browse
-- Buy against a run with it: the same steps must end the same way, with no purchase call from Going Once.
local PURCHASE_CALLS = { PlaceBid = true, StartCommoditiesPurchase = true, ConfirmCommoditiesPurchase = true }

local function runBlizzardFlow(addon, steps)
	local s = open({ addon = addon })
	s.sim:takeErrors()
	local seen = steps(s)
	local calls, ours = {}, 0
	for _, call in ipairs(s.server.calls) do
		if PURCHASE_CALLS[call.name] then
			calls[#calls + 1] = call.name .. (call.taint and ("@" .. call.taint) or "")
			if call.taint == "GoingOnce" then
				ours = ours + 1
			end
		end
	end
	local messages = {}
	for _, e in ipairs(s.sim:takeErrors()) do
		messages[#messages + 1] = tostring(e.message):sub(1, 120)
	end
	table.sort(messages)
	return table.concat(seen, ",") .. " | " .. table.concat(calls, ",") .. " | " .. table.concat(messages, ";"), ours
end

local function gearSteps(s)
	local G = s.G
	s.sim:click(s:row(2001))
	s.server:tick(0.3)
	local frame = G.AuctionHouseFrame.ItemBuyFrame
	for _, row in ipairs(frame.ItemList.ScrollBox:GetFrames()) do
		if row.rowData and row.rowData.auctionID == 101 then
			s.sim:click(row)
		end
	end
	s.server:tick(0.1)
	s.sim:click(frame.BuyoutFrame.BuyoutButton)
	s.server:tick(0.1)
	local dialog = G.StaticPopup_FindVisible("BUYOUT_AUCTION")
	if dialog then
		s.sim:click(dialog:GetButton1())
		s.server:tick(0.3)
	end
	return {
		"view " .. tostring(frame:IsShown()),
		"selected " .. tostring(frame.auctionID),
		"popup " .. tostring(dialog ~= nil),
	}
end

local function commoditySteps(s)
	local G = s.G
	s.sim:click(s:row(118))
	s.server:tick(0.3)
	local frame = G.AuctionHouseFrame.CommoditiesBuyFrame
	s.sim:click(frame.BuyDisplay.BuyButton)
	s.server:tick(0.3)
	local dialog = G.AuctionHouseFrame.BuyDialog
	local seen = {
		"view " .. tostring(frame:IsShown()),
		"dialog " .. tostring(dialog:IsShown()),
		"buy now " .. tostring(dialog.BuyNowButton:IsShown()),
	}
	if dialog.BuyNowButton:IsShown() then
		s.sim:click(dialog.BuyNowButton)
		s.server:tick(0.3)
	end
	return seen
end

test("Blizzard's own gear buyout runs as it does without Going Once", function()
	local without = runBlizzardFlow(false, gearSteps)
	local with, ours = runBlizzardFlow(nil, gearSteps)
	eq(with, without, "same steps, same result")
	eq(ours, 0, "no purchase call from Going Once")
end)

test("Blizzard's own trade good purchase runs as it does without Going Once", function()
	local without = runBlizzardFlow(false, commoditySteps)
	local with, ours = runBlizzardFlow(nil, commoditySteps)
	eq(with, without, "same steps, same result")
	eq(ours, 0, "no purchase call from Going Once")
end)

test("the options live in the settings panel, and /goingonce opens it", function()
	local s = open()
	local G = s.G
	local opened
	s.sim.impl["C_SettingsUtil.OpenSettingsPanel"] = function(categoryID)
		opened = categoryID
	end
	local auto = G.Settings.GetSetting("GoingOnce_autoConfirm")
	local announce = G.Settings.GetSetting("GoingOnce_announce")
	local gear = G.Settings.GetSetting("GoingOnce_confirmAbove")
	ok(auto and announce and gear, "settings registered")
	eq(gear:GetValue(), 50 * GOLD, "50g by default")
	s.sim.run(function()
		auto:SetValue(false)
		announce:SetValue(false)
		gear:SetValue(1 * GOLD + 50 * SILVER + 20)
	end)
	local db = s.sim:savedState().GoingOnceDB
	eq(db.autoConfirm, false, "auto confirm off")
	eq(db.announce, false, "chat line off")
	eq(db.confirmAbove, 15020, "second click from 1g 50s 20c")
	s.sim:slash("/goingonce")
	ok(opened, "settings panel opened")
	local category = G.Settings.GetCategory(opened)
	eq(category and category:GetName(), "Going Once", "on Going Once's page")
	noAddonErrors(s)
end)

test("the second-click amount takes gold, silver and copper in the settings panel", function()
	local s = open()
	local G = s.G
	local opened
	s.sim.impl["C_SettingsUtil.OpenSettingsPanel"] = function(categoryID)
		opened = categoryID
	end
	s.sim:slash("/goingonce")
	local category = opened and G.Settings.GetCategory(opened)
	ok(category, "category registered")
	s.sim.run(function()
		G.SettingsPanel:Show()
		G.SettingsPanel:SelectCategory(category)
	end)
	s.server:tick(0.1)
	local row
	for _, frame in ipairs(G.SettingsPanel:GetSettingsList().ScrollBox:GetFrames()) do
		if frame.Input and frame.data and frame.data.setting:GetVariable() == "GoingOnce_confirmAbove" then
			row = frame
		end
	end
	ok(row, "the money row is shown")
	eq(row.Input.gold:GetText(), "50", "gold box shows the default")
	s.sim:input(function()
		row.Input.gold:SetText("1")
		row.Input.silver:SetText("50")
		row.Input.copper:SetText("20")
	end)
	eq(s.sim:savedState().GoingOnceDB.confirmAbove, 15020, "typed amount saved")
	s.sim:input(function()
		row.Input.gold:SetText("")
		row.Input.silver:SetText("")
		row.Input.copper:SetText("")
	end)
	eq(s.sim:savedState().GoingOnceDB.confirmAbove, 0, "empty is never")
	eq(row.Hint:GetText(), "Never", "says so")
	s.sim.run(function()
		G.Settings.GetSetting("GoingOnce_confirmAbove"):SetValue(3 * GOLD + 7)
	end)
	eq(row.Input.gold:GetText() .. "/" .. row.Input.copper:GetText(), "3/7", "boxes follow the setting")
	eq(row.Hint:GetText(), "", "hint gone")
	noAddonErrors(s)
end)

-- The rows of Going Once's page in Blizzard's settings panel, opened as /goingonce opens it.
local function settingsRows(s)
	local G = s.G
	local opened
	s.sim.impl["C_SettingsUtil.OpenSettingsPanel"] = function(categoryID)
		opened = categoryID
	end
	s.sim:slash("/goingonce")
	s.sim.run(function()
		G.SettingsPanel:Show()
		G.SettingsPanel:SelectCategory(G.Settings.GetCategory(opened))
	end)
	s.server:tick(0.1)
	return G.SettingsPanel:GetSettingsList().ScrollBox:GetFrames()
end

local function leftX(region)
	for i = 1, region:GetNumPoints() do
		local point, _, relativePoint, x = region:GetPoint(i)
		if point == "LEFT" then
			return relativePoint .. " " .. x
		end
	end
end

test("the settings rows line up, and Forget clears the saved amounts", function()
	local s = open({ saved = { GoingOnceDB = { amounts = { [2589] = 20 } } } })
	local checkbox, money, forget
	for _, row in ipairs(settingsRows(s)) do
		if row.Checkbox then
			checkbox = row.Checkbox
		elseif row.Input then
			money = row.Input
		elseif row.Button and row.data and row.data.buttonText == "Forget" then
			forget = row.Button
		end
	end
	ok(checkbox and money and forget, "a checkbox, the money boxes and Forget")
	eq(leftX(checkbox), "CENTER -80", "Blizzard's checkbox")
	-- The gold box draws its border 5 outside itself.
	eq(leftX(money), "CENTER -75", "money boxes start where the checkbox does")
	eq(leftX(forget), "CENTER -80", "Forget starts there too")
	eq(forget:GetWidth(), 191, "and is as wide as the money boxes")
	s.sim:click(forget)
	eq(s.sim:savedState().GoingOnceDB.amounts[2589], nil, "amounts forgotten")
	ok(s:chat():find("trade goods buy one at a time again", 1, true), "says so: " .. s:chat())
	noAddonErrors(s)
end)

test("Shift-click chooses a trade good's amount; it never buys gear", function()
	local s = open()
	s:hoverButton(118)
	ok(s:tooltip():find("Right-click or Shift-click to choose how many.", 1, true), "tooltip says how: " .. s:tooltip())
	s.sim.modifiers.shift = true
	s:click(118)
	s.sim.modifiers.shift = false
	eq(s.server:count("StartCommoditiesPurchase"), 0, "no purchase")
	local box = s.G.GameTooltip:GetOwner()
	ok(box and box.SetNumeric, "amount box shown")
	box:SetText("5")
	s.sim:input(function()
		box:GetScript("OnEnterPressed")(box)
	end)
	s.server:tick(0.2)
	eq(s:label(118), "Buy 5", "amount kept")
	s:hoverButton(2001)
	s.sim.modifiers.shift = true
	s:click(2001)
	s.sim.modifiers.shift = false
	eq(s.server:count("PlaceBid"), 0, "a Shift-click on gear does not buy")
	noAddonErrors(s)
end)

-- A player asked to buy several of one armor piece at once (2026-12-08). PlaceBid takes one auction, and Forever
-- blocked a second one sent from the same click (Patrick's test, same day), so each piece takes a click.
test("several of a gear item: right-click picks how many, each click buys one and the button counts down", function()
	local s = open()
	s:hoverButton(2006)
	ok(s:tooltip():find("Right-click or Shift-click to choose how many.", 1, true), "gear says how: " .. s:tooltip())
	s:click(2006, "RightButton")
	local box = s.G.GameTooltip:GetOwner()
	ok(box and box.SetNumeric, "amount box shown")
	box:SetText("2")
	s.sim:input(function()
		box:GetScript("OnEnterPressed")(box)
	end)
	s.server:tick(0.2)
	eq(s:label(2006), "Buy (2)", "two to buy")
	ok(s:tooltip():find("Buying 2, one per click: about 2g in all.", 1, true), "tooltip: " .. s:tooltip())
	eq(s.server:count("PlaceBid"), 0, "choosing buys nothing")
	s:click(2006)
	eq(s.server:count("PlaceBid"), 1, "one per click")
	s.server:tick(0.8)
	eq(s:label(2006), "Buy (1)", "one to go")
	s:click(2006)
	eq(s.server:count("PlaceBid"), 2, "the second")
	s.server:tick(0.8)
	eq(s:label(2006), "Buy", "done")
	eq(s.server.money, 98 * GOLD, "paid for two")
	noAddonErrors(s)
end)

test("the first single trade good bought tells once how to buy more", function()
	local s = open()
	s:hoverButton(118)
	s:click(118)
	local tip = "to buy more than one, right-click or Shift-click a trade good's Buy button."
	ok(s:chat():find(tip, 1, true), "tip shown: " .. s:chat())
	s.server:tick(1)
	s:click(118)
	local _, count = s:chat():gsub("to buy more than one", "")
	eq(count, 1, "only once")
	eq(s.sim:savedState().GoingOnceDB.amountTip, true, "remembered")
	noAddonErrors(s)
end)

test("gear from an odd second-click amount up asks twice; cheaper buys at once", function()
	local s = open({ saved = { GoingOnceDB = { confirmAbove = 1 * GOLD + 50 * SILVER + 20 } } })
	s:hoverButton(2006)
	s:click(2006)
	eq(s.server:count("PlaceBid"), 1, "1g bought on one click")
	s.server:tick(1)
	s:hoverButton(2001)
	ok(s:tooltip():find("Click twice to buy (1g 50s 20c or more)", 1, true), "tooltip says so: " .. s:tooltip())
	s:click(2001)
	eq(s.server:count("PlaceBid"), 1, "2g only armed")
	s:click(2001)
	eq(s.server:count("PlaceBid"), 2, "second click buys")
	noAddonErrors(s)
end)

test("a purchase says in chat what it cost", function()
	local s = open()
	s:hoverButton(2001)
	s:click(2001)
	ok(s:chat():find("bought .*Test Sword.* for 2g"), "gear line: " .. s:chat())
	s:hoverButton(118)
	s:click(118)
	ok(s:chat():find("bought 1 .*Minor Healing Potion.* for 10s %(10s each%)"), "trade good line: " .. s:chat())
	noAddonErrors(s)
end)

test("the chat line can be turned off", function()
	local s = open({ saved = { GoingOnceDB = { announce = false } } })
	s:hoverButton(2001)
	s:click(2001)
	eq(s:chat():find("bought", 1, true), nil, "no line")
	noAddonErrors(s)
end)

test("a refused purchase says nothing was bought", function()
	local s = open()
	s:hoverButton(2001)
	-- someone else buys it between the read and the click
	table.remove(s.server.items["2001:0:0:0"].auctions, 1)
	s:click(2001)
	ok(s:chat():find("refused that purchase", 1, true), "says so: " .. s:chat())
	ok(s:chat():find("Nothing was bought", 1, true), "nothing bought")
	eq(s.server.money, 100 * GOLD, "no money spent")
	noAddonErrors(s)
end)

-- In game (2026-11-15 and 16): the server answered 2 of 7 logged buyouts with "Internal auction error" within 30 ms,
-- then sold the item 2 to 3 seconds later.
test("a buyout the server answers with an error still goes through, and chat says so", function()
	local s = open({ spec = { strayError = 10, buyAnswer = 2.5, wonNotice = true } })
	local flashed = s:watchErrors()
	s:hoverButton(2001)
	s:click(2001, nil, 1)
	eq(#flashed, 1, "an error nothing explains is flashed as ever")
	eq(s:label(2001), "...", "still waiting for the bid's answer")
	eq(s:chat():find("refused", 1, true), nil, "no refusal: " .. s:chat())
	s.server:tick(2)
	ok(s:chat():find("bought .*Test Sword.* for 2g%."), "bought line: " .. s:chat())
	ok(s:chat():find('The "Internal auction error" message did not stop it.', 1, true), "explains: " .. s:chat())
	eq(s:chat():find("Nothing was bought", 1, true), nil, "no false claim: " .. s:chat())
	eq(s.server.money, 98 * GOLD, "paid")
	noAddonErrors(s)
end)

-- In game (2026-11-15 to 18): all 4 logged buyouts at a price with copper in it drew "Internal auction error" and
-- were sold 2 to 3 seconds later; none of the 12 at a whole silver price did.
local COPPER_PRICED = {
	{
		itemID = 2001,
		name = "Test Sword",
		auctions = { { id = 101, buyout = 2 * GOLD + 98 }, { id = 102, buyout = 3 * GOLD } },
	},
}

test("a buyout at a price with copper does not flash the error the server always answers it with", function()
	local s = open({ spec = { items = COPPER_PRICED, buyAnswer = 2.5, wonNotice = true } })
	local flashed = s:watchErrors()
	s:hoverButton(2001)
	s:click(2001, nil, 1)
	eq(s.server:count("PlaceBid"), 1, "bid sent")
	eq(s.server.errors, 1, "the server sent its error")
	eq(#flashed, 0, "nothing flashed: " .. table.concat(flashed, " / "))
	eq(s:label(2001), "...", "still waiting for the bid's answer")
	s.server:tick(2)
	ok(s:chat():find("bought .*Test Sword.* for 2g"), "bought line: " .. s:chat())
	eq(s:chat():find("did not stop it", 1, true), nil, "no word about a message nobody saw: " .. s:chat())
	eq(#flashed, 0, "nothing flashed afterwards either")
	eq(s.server.money, 98 * GOLD - 98, "paid")
	noAddonErrors(s)
end)

test("other errors still flash, once each, during and after a buyout at a price with copper", function()
	local s = open({ spec = { items = COPPER_PRICED, buyAnswer = 2.5 } })
	local flashed = s:watchErrors()
	local busy = s.G.Enum.AuctionHouseError.IsBusy
	s:hoverButton(2001)
	s:click(2001, nil, 1)
	s.server:fire("AUCTION_HOUSE_SHOW_ERROR", busy)
	eq(#flashed, 1, "flashed once while the bid is out: " .. table.concat(flashed, " / "))
	s.server:tick(2)
	ok(s:chat():find("bought .*Test Sword"), "bought: " .. s:chat())
	s.server:fire("AUCTION_HOUSE_SHOW_ERROR", busy)
	eq(#flashed, 2, "and once after it, by Blizzard's frame again")
	s.server:fire("AUCTION_HOUSE_SHOW_ERROR", 10)
	eq(#flashed, 3, "the internal error too, now that no bid explains it")
	noAddonErrors(s)
end)

test("a refused buyout at a price with copper still flashes why", function()
	local s = open({ spec = { items = COPPER_PRICED } })
	local flashed = s:watchErrors()
	s:hoverButton(2001)
	table.remove(s.server.items["2001:0:0:0"].auctions, 1)
	s:click(2001)
	eq(s.server:count("PlaceBid"), 1, "bid sent")
	eq(#flashed, 1, "flashed once: " .. table.concat(flashed, " / "))
	ok(s:chat():find("refused that purchase", 1, true), "chat says so: " .. s:chat())
	s.server:fire("AUCTION_HOUSE_SHOW_ERROR", 10)
	eq(#flashed, 2, "Blizzard's frame hears errors again")
	noAddonErrors(s)
end)

test("closing the auction house during a buyout at a price with copper leaves errors flashing", function()
	local s = open({ spec = { items = COPPER_PRICED, buyAnswer = 2.5 } })
	local flashed = s:watchErrors()
	s:hoverButton(2001)
	s:click(2001, nil, 0.2)
	s.sim.run(function()
		s.G.HideUIPanel(s.G.AuctionHouseFrame)
	end)
	s.server:fire("AUCTION_HOUSE_CLOSED")
	s.server:tick(3)
	eq(
		s.G.AuctionHouseFrame:IsEventRegistered("AUCTION_HOUSE_SHOW_ERROR"),
		false,
		"closed, Blizzard's frame listens for nothing"
	)
	s.sim:showPanel(s.G.AuctionHouseFrame)
	s.server:tick(0.2)
	s.server:fire("AUCTION_HOUSE_SHOW_ERROR", 10)
	eq(#flashed, 1, "open again, it flashes errors: " .. table.concat(flashed, " / "))
	noAddonErrors(s)
end)

test("a trade good bought through an unclear error is announced", function()
	local s = open({ spec = { strayError = 10, buyAnswer = 2.5 } })
	s:hoverButton(118)
	s:click(118, nil, 3)
	ok(s:chat():find("bought 1 .*Minor Healing Potion.* for 10s"), "bought line: " .. s:chat())
	eq(s:chat():find("refused", 1, true), nil, "no refusal: " .. s:chat())
	noAddonErrors(s)
end)

test("an unclear error with no answer says to check the mail, not that nothing was bought", function()
	local s = open({ spec = { strayError = 10, buySilent = true } })
	s:hoverButton(2001)
	s:click(2001, nil, 4)
	eq(s:chat():find("answered with an error", 1, true), nil, "still waiting after 4 seconds: " .. s:chat())
	s.server:tick(2)
	ok(s:chat():find("answered with an error (", 1, true), "says so: " .. s:chat())
	ok(s:chat():find("Check your mail", 1, true), "points at the mail: " .. s:chat())
	eq(s:chat():find("Nothing was bought", 1, true), nil, "no false claim: " .. s:chat())
	eq(s:label(2001), "Buy", "button back")
	noAddonErrors(s)
end)

test("a purchase answered after it was given up on is still reported", function()
	local s = open({ spec = { strayError = 10, buyAnswer = 8, wonNotice = true } })
	s:hoverButton(2001)
	s:click(2001, nil, 6)
	ok(s:chat():find("answered with an error (", 1, true), "gave up: " .. s:chat())
	s.server:tick(3)
	ok(s:chat():find("bought .*Test Sword.* for 2g after all%."), "late line: " .. s:chat())
	noAddonErrors(s)
end)

test("the You won an auction notice settles a bid on its own", function()
	local s = open({ spec = { noCompletedEvent = true, wonNotice = true } })
	s:hoverButton(2001)
	s:click(2001)
	ok(s:chat():find("bought .*Test Sword.* for 2g%."), "bought line: " .. s:chat())
	noAddonErrors(s)
end)

test("no read goes out while a trade good's quote is open", function()
	local s = open({ saved = { GoingOnceDB = { amounts = { [2589] = 20 } } } })
	s:hoverButton(2589)
	s:click(2589)
	eq(s:label(2589), "11s", "quote open, waiting for the click")
	local searches = s.server:count("SendSearchQuery")
	s:hoverRow(2001, 0.6)
	eq(s.server:count("SendSearchQuery"), searches, "the read waits")
	eq(s:label(2001), "...", "and the row shows it")
	s:hoverButton(2589)
	eq(s:label(2001), "Buy", "a read still held back is dropped when the mouse leaves its row")
	s:click(2589)
	eq(s.server:count("ConfirmCommoditiesPurchase"), 1, "confirmed")
	eq(s.server.money, 100 * GOLD - 1100, "the quote was still good")
	eq(s.server:count("SendSearchQuery"), searches + 1, "only the trade good is read again after")
	noAddonErrors(s)
end)

test("a read held back by a quote goes out when the quote is gone", function()
	local s = open({ saved = { GoingOnceDB = { amounts = { [2589] = 20 } } } })
	s:hoverButton(2589)
	s:click(2589)
	eq(s:label(2589), "11s", "quote open, waiting for the click")
	local searches = s.server:count("SendSearchQuery")
	s:hoverRow(2001, 31)
	eq(s:label(2589), "Buy 20", "the quote ran out")
	eq(s.server:count("SendSearchQuery"), searches + 1, "the held read went out")
	eq(s:label(2001), "Buy", "and was answered")
	noAddonErrors(s)
end)

test("a trade good is read again when another item was searched since", function()
	local s = open()
	s:hoverRow(118)
	s:hoverRow(2001)
	s.sim:hover(s:button(118))
	s.sim:click(s:button(118))
	eq(s.server:count("StartCommoditiesPurchase"), 0, "the click only reads")
	s.server:tick(0.4)
	s:click(118)
	eq(s.server:count("StartCommoditiesPurchase"), 1, "bought on the next click")
	eq(s.server.money, 100 * GOLD - 10 * SILVER, "paid")
	noAddonErrors(s)
end)

test("purchases are logged for later", function()
	local s = open()
	s:hoverButton(2001)
	s:click(2001)
	-- another addon's request
	s.sim.run(function()
		s.G.C_AuctionHouse.QueryOwnedAuctions({})
	end)
	local log = table.concat(s.sim:savedState().GoingOnceDB.log, "\n")
	ok(log:find("bid 2001:0:0:0 auction 101 buyout 20000", 1, true), "bid logged:\n" .. log)
	ok(log:find("sent PlaceBid 101 20000", 1, true), "request logged:\n" .. log)
	ok(log:find("bought 2001:0:0:0", 1, true), "result logged")
	ok(log:find("sent QueryOwnedAuctions {}", 1, true), "other senders' requests logged:\n" .. log)
	noAddonErrors(s)
end)

test("Going Once adds no Blizzard errors", function()
	-- Both runs see the same server events; only the run with the addon clicks its buttons.
	local function blizzardErrors(addon)
		local s = open({ addon = addon })
		s:hoverRow(2001)
		s:hoverRow(118)
		if addon ~= false then
			s:hoverButton(2001)
			s:click(2001)
			s:hoverButton(118)
			s:click(118)
		else
			s.server:fire("PLAYER_MONEY")
		end
		s.server:tick(2)
		s.sim.run(function()
			s.G.HideUIPanel(s.G.AuctionHouseFrame)
		end)
		s.server:fire("AUCTION_HOUSE_CLOSED")
		s.server:tick(0.2)
		local counts = {}
		for _, e in ipairs(s.sim:takeErrors()) do
			local m = tostring(e.message):sub(1, 160)
			counts[m] = (counts[m] or 0) + 1
		end
		return counts
	end
	local without = blizzardErrors(false)
	local with = blizzardErrors(true)
	local extra = {}
	for m in pairs(with) do
		if not without[m] then
			extra[#extra + 1] = m
		end
	end
	if #extra > 0 then
		error("errors only with Going Once:\n" .. table.concat(extra, "\n"))
	end
end)

---------------------------------------------------------------------------------------------------------------
-- Prices: scans, houses, tooltips and other addons
---------------------------------------------------------------------------------------------------------------

-- Eight browse rows (six items, two trade goods), three to a page: a scan takes three answers.
local PAGED = { browsePage = 3 }

-- Opens the auction house and lets the scan on open run to its end.
local function scanned(opts)
	opts = opts or {}
	opts.noSearch = true
	opts.spec = opts.spec or PAGED
	local s = open(opts)
	s.server:tick(2)
	return s
end

test("opening the auction house scans every price, page by page, and says so", function()
	local s = open({ noSearch = true, spec = PAGED })
	s.server:tick(0.5)
	eq(s.server:count("SendBrowseQuery"), 0, "it waits a moment for Blizzard's own first search")
	s.server:tick(1.5)
	eq(s.server:count("SendBrowseQuery"), 1, "the scan's search")
	eq(s.server:last("SendBrowseQuery").args[1].searchString, "", "for everything")
	-- Blizzard's list asks for more of a short list too, as it does for Auctionator's scan in game.
	eq(#s.server.browse, 8, "every page came")
	ok(s:status():find("Horde auction house prices: 8 items, just now", 1, true), "status: " .. s:status())
	ok(s:chat():find("scanning the Horde auction house for prices. Hold Shift", 1, true), "first time: " .. s:chat())
	ok(s:chat():find("Horde auction house prices updated: 8 items in 1 s.", 1, true), "done: " .. s:chat())
	local house = s:house("Horde")
	ok(house, "prices saved for the Horde auction house")
	eq(house.price[2589], 50, "linen's cheapest")
	eq(house.listed[2589], 40, "linen listed")
	eq(house.price[2001], 2 * GOLD, "the sword's cheapest")
	eq(house.listed[2002], 3, "every helm auction counted")
	ok(house.scanned, "scan time kept")
	noAddonErrors(s)
end)

test("holding Shift as it opens skips the scan; the status line scans on a click", function()
	local s = open({ noSearch = true, shift = true, spec = PAGED })
	s.server:tick(2)
	eq(s.server:count("SendBrowseQuery"), 0, "no scan")
	ok(
		s:status():find("No prices from the Horde auction house yet. Click to scan.", 1, true),
		"says so: " .. s:status()
	)
	s.sim:click(s.G.GoingOnceScanStatus)
	s.server:tick(1)
	eq(s.server:count("SendBrowseQuery"), 1, "scanned on the click")
	ok(s:status():find("prices: 8 items", 1, true), "status: " .. s:status())
	noAddonErrors(s)
end)

test("with the scan on open turned off, it only scans on a click", function()
	local s = open({ noSearch = true, saved = { GoingOnceDB = { scanOnOpen = false } } })
	s.server:tick(2)
	eq(s.server:count("SendBrowseQuery"), 0, "no scan")
	noAddonErrors(s)
end)

test("each house is scanned on open at most every 15 minutes", function()
	local s = scanned()
	eq(s.server:count("SendBrowseQuery"), 1, "first visit")
	s:closeHouse()
	s:openHouse("Horde")
	s.server:tick(2)
	eq(s.server:count("SendBrowseQuery"), 1, "not again so soon")
	s:closeHouse()
	local key = select(2, s:house("Horde"))
	s.G.GoingOncePrices.houses[key].scanned = s.G.GetServerTime() - 16 * 60
	s:openHouse("Horde")
	s.server:tick(2)
	eq(s.server:count("SendBrowseQuery"), 2, "again after 15 minutes")
	noAddonErrors(s)
end)

test("a search of your own stops the scan; what it found stays", function()
	local s = open({ noSearch = true, spec = { browsePage = 3, latency = 0.3 } })
	s.server:tick(1.35)
	eq(s.server:countOurs("RequestMoreBrowseResults"), 1, "the scan is on its second page")
	s:search()
	s.server:tick(1)
	eq(s.server:countOurs("RequestMoreBrowseResults"), 1, "and asks for no more")
	ok(s:status():find("stopped at 3 items", 1, true), "status: " .. s:status())
	local house = s:house("Horde")
	eq(house.price[2001], 2 * GOLD, "the first page's prices are kept")
	eq(house.scanned, nil, "the house does not count as scanned")
	noAddonErrors(s)
end)

-- The calls of that name Going Once made, as their places in the server's call log.
local function ourCalls(s, name)
	local at = {}
	for i, call in ipairs(s.server.calls) do
		if call.name == name and call.taint == "GoingOnce" then
			at[#at + 1] = i
		end
	end
	return at
end

-- 240 rows in four pages of 60, or more with more fillers. Blizzard's list asks for more by itself while fewer than 30
-- rows are left below the last it shows, so with shorter pages it would finish a scan that Going Once holds; in game
-- a page is 500 rows.
local function bigScan(fillerCount)
	local items = deepcopy(SPEC.items)
	for _, item in ipairs(fillers(fillerCount or 232)) do
		items[#items + 1] = item
	end
	return { items = items, browsePage = 60, latency = 0.5 }
end

-- Ticks until the scan's first page is in.
local function firstPage(s)
	for _ = 1, 50 do
		if s.server.browse and #s.server.browse >= 60 then
			return
		end
		s.server:tick(0.1)
	end
	error("the scan's first page never came", 2)
end

test("a read during a scan goes out at once, and the scan goes on a few seconds later", function()
	local s = open({ noSearch = true, spec = bigScan() })
	firstPage(s)
	ok(s:status():find("Scanning", 1, true), "scanning: " .. s:status())
	s:hoverButton(118, 0.8)
	eq(s.server:count("SendSearchQuery"), 1, "the read did not wait for the scan")
	eq(s:label(118), "Buy", "ready")
	local pages = s.server:countOurs("RequestMoreBrowseResults")
	s.server:tick(1.5)
	eq(s.server:countOurs("RequestMoreBrowseResults"), pages, "no page right after a read: a click may follow")
	ok(s:status():find("Scanning", 1, true), "still scanning: " .. s:status())
	s.server:tick(4)
	ok(s:status():find("Horde auction house prices: 240 items", 1, true), "then it finished: " .. s:status())
	eq(#s.server.browse, 240, "every page came")
	noAddonErrors(s)
end)

test("a Buy click during a scan buys, with no page while the purchase is out, and the scan finishes", function()
	local s = open({ noSearch = true, spec = bigScan() })
	firstPage(s)
	s:click(118, nil, 0.8)
	s:click(118, nil, 2)
	ok(s:chat():find("bought 1 .*Minor Healing Potion.* for 10s"), "bought: " .. s:chat())
	local quote, confirm = ourCalls(s, "StartCommoditiesPurchase")[1], ourCalls(s, "ConfirmCommoditiesPurchase")[1]
	ok(quote and confirm, "quoted and confirmed")
	for _, page in ipairs(ourCalls(s, "RequestMoreBrowseResults")) do
		ok(page < quote or page > confirm, "no page between the quote and its confirm")
	end
	s.server:tick(3)
	ok(s:status():find("Horde auction house prices: 240 items", 1, true), "the scan finished: " .. s:status())
	noAddonErrors(s)
end)

test("the status line shows how far a scan is against the last one", function()
	local s = open({ noSearch = true, spec = bigScan() })
	s.server:tick(4)
	eq(s:house("Horde").scannedRows, 240, "the rows of the last scan are kept")
	s.sim:click(s.G.GoingOnceScanStatus)
	s.server:tick(0.7)
	eq(s:status(), "Scanning the Horde auction house: 25%. Click to pause.", "a quarter in")
	s.server:tick(3)
	ok(s:status():find("prices: 240 items", 1, true), "done: " .. s:status())
	noAddonErrors(s)
end)

-- A player found no way to pause a scan from its line (2026-12-08).
test("a click on the status line pauses the scan, and another lets it go on", function()
	local s = open({ noSearch = true, spec = bigScan() })
	firstPage(s)
	eq(s:status(), "Scanning the Horde auction house: 60 items. Click to pause.", "says a click pauses it")
	s.sim:hover(s.G.GoingOnceScanStatus)
	ok(s:tooltip():find("Click to pause the scan.", 1, true), "tooltip: " .. s:tooltip())
	s.sim:click(s.G.GoingOnceScanStatus)
	ok(s:tooltip():find("Click to go on with the scan.", 1, true), "tooltip after the click: " .. s:tooltip())
	-- The page asked for before the click still comes.
	s.server:tick(1)
	eq(s:status(), "Scan paused at 120 items. Click to go on.", "paused")
	local pages = s.server:countOurs("RequestMoreBrowseResults")
	s.server:tick(6)
	eq(s.server:countOurs("RequestMoreBrowseResults"), pages, "no page while paused")
	s.sim:click(s.G.GoingOnceScanStatus)
	s.server:tick(0.1)
	eq(s.server:countOurs("RequestMoreBrowseResults"), pages + 1, "the next page at once")
	s.server:tick(3)
	ok(s:status():find("Horde auction house prices: 240 items", 1, true), "then it finished: " .. s:status())
	eq(#s.server.browse, 240, "every page came")
	eq(s:house("Horde").scannedRows, 240, "kept as a whole scan")
	noAddonErrors(s)
end)

-- The refresh a read causes comes up to 0.58 s after it (in game, 2026-11-18); a scan sent meanwhile must not take it
-- for its own first answer, which would keep the list's older prices and drop the scan's first page.
test("a scan right after a read waits out the read's refresh", function()
	local s = open({
		spec = { browsePage = 3, browseRefreshOnSearch = true, browseRefreshDelay = 0.1, browseAnswer = 0.4 },
	})
	s.server:tick(0.5)
	-- the sword gets cheaper after the list was searched
	s.server.items["2001:0:0:0"].auctions[1].buyout = 1 * GOLD
	s.sim:hover(s:button(2002))
	s.server:tick(0.1)
	eq(s.server:count("SendSearchQuery"), 1, "a read went out")
	s.sim:hover(s.G.GoingOnceScanStatus)
	s.sim:click(s.G.GoingOnceScanStatus)
	s.server:tick(4)
	eq(s:house("Horde").price[2001], 1 * GOLD, "the scan's own answer is kept")
	ok(s:status():find("prices: 8 items", 1, true), "status: " .. s:status())
	noAddonErrors(s)
end)

-- Blizzard searches the favorites as its frame shows; a slow answer to that must not pass for the scan's.
test("the scan on open waits for the favorites search Blizzard sends first", function()
	local s = open({ noSearch = true, spec = { browsePage = 3, browseAnswer = 1.5, favorites = { 2001 } } })
	s.sim.run(function()
		s.G.C_AuctionHouse.SearchForFavorites({})
	end)
	s.server:tick(1.3)
	eq(s.server:count("SendBrowseQuery"), 0, "no scan while the favorites are unanswered")
	s.server:tick(0.6)
	eq(s.server:count("SendBrowseQuery"), 1, "the scan once they are")
	s.server:tick(3)
	ok(s:status():find("prices: 8 items", 1, true), "status: " .. s:status())
	noAddonErrors(s)
end)

test("another addon's scan of the whole house is kept as Going Once's own", function()
	local s = open({ noSearch = true, shift = true, spec = PAGED })
	s.server:tick(1)
	s.sim.run(function()
		s.G.C_AuctionHouse.SendBrowseQuery({ searchString = "", sorts = {}, filters = {}, itemClassFilters = {} })
	end)
	-- Its pages come as Blizzard's list (or that addon) asks for them.
	s.server:tick(1)
	eq(
		s.server:countOurs("SendBrowseQuery") + s.server:countOurs("RequestMoreBrowseResults"),
		0,
		"Going Once asked for nothing"
	)
	ok(s:status():find("Horde auction house prices: 8 items", 1, true), "status: " .. s:status())
	eq(s:chat():find("prices updated", 1, true), nil, "the other addon says so, not Going Once")
	ok(s:house("Horde").scanned, "the house counts as scanned")
	noAddonErrors(s)
end)

test("while Auctionator is loaded, Going Once does not scan on its own or answer for it", function()
	local s = open({ noSearch = true, stubs = { Auctionator = { prices = { [2589] = 77 } } } })
	s.server:tick(2)
	eq(s.server:count("SendBrowseQuery"), 0, "Auctionator scans")
	local price
	s.sim.run(function()
		price = s.G.Auctionator.API.v1.GetAuctionPriceByItemID("Test", 2589)
	end)
	eq(price, 77, "Auctionator's own API answers")
	noAddonErrors(s)
end)

test("a neutral auction house keeps its prices apart, and tooltips show both", function()
	local s = scanned()
	s:closeHouse()
	s.server.commodities[2589].tiers[1].unitPrice = 70
	s.server.commodities[2589].tiers[1].quantity = 4
	s:openHouse(nil)
	s.server:tick(2)
	local horde, neutral = s:house("Horde"), s:house("Neutral")
	ok(neutral, "the neutral house has prices of its own")
	eq(neutral.price[2589], 60, "neutral linen")
	eq(horde.price[2589], 50, "Horde linen unchanged")
	local tip = s:itemTooltip(2589)
	ok(tip:find("Horde AH 1m, 40 listed = 50c", 1, true), "Horde line: " .. tip)
	ok(tip:find("Neutral AH 1m, 34 listed = 60c", 1, true), "neutral line: " .. tip)
	noAddonErrors(s)
end)

test("item tooltips add nothing for an item never seen, or with the option off", function()
	local s = scanned()
	eq(s:itemTooltip(9999):find("AH", 1, true), nil, "nothing for an unseen item")
	s.sim.run(function()
		s.G.Settings.GetSetting("GoingOnce_tooltipPrices"):SetValue(false)
	end)
	eq(s:itemTooltip(2589):find("AH", 1, true), nil, "nothing with the option off")
	noAddonErrors(s)
end)

test("the tooltip's trend line compares with the usual price of the last days", function()
	local s = scanned()
	local _, key = s:house("Horde")
	local house = s.G.GoingOncePrices.houses[key]
	local today = house.day[2589]
	house.history[2589] = string.format("%d,50,30 %d,40,30 %d,40,30", today - 3, today - 2, today - 1)
	local tip = s:itemTooltip(2589)
	ok(tip:find("4 days = +25%, 40 listed (avg 33)", 1, true), "trend: " .. tip)
	noAddonErrors(s)
end)

test("other addons read the prices through Auctionator's API while it is not installed", function()
	local s = scanned()
	local G = s.G
	local got = {}
	s.sim.run(function()
		local api = G.Auctionator.API.v1
		got.linen = api.GetAuctionPriceByItemID("SkillUpForever", 2589)
		got.sword =
			api.GetAuctionPriceByItemLink("Syndicator", "|cff1eff00|Hitem:2001::::::::60:::::::::|h[Test Sword]|h|r")
		got.age = api.GetAuctionAgeByItemID("SkillUpForever", 2589)
		got.exact = api.IsAuctionDataExactByItemID("DisenchantBuddy", 2589)
		got.unseen = api.GetAuctionPriceByItemID("DisenchantBuddy", 9999)
		got.lists = api.CreateShoppingList
		got.badCaller = not pcall(api.GetAuctionPriceByItemID, nil, 2589)
		api.RegisterForDBUpdate("SkillUpForever", function()
			got.updates = (got.updates or 0) + 1
		end)
	end)
	eq(got.linen, 50, "price by item ID")
	eq(got.sword, 2 * GOLD, "price by link")
	eq(got.age, 0, "seen today")
	eq(got.exact, true, "exact")
	eq(got.unseen, nil, "nothing for an item never seen")
	eq(got.lists, nil, "no shopping lists: those stay Auctionator's")
	eq(got.badCaller, true, "a caller must name itself")
	s.sim:click(s.G.GoingOnceScanStatus)
	s.server:tick(2)
	ok((got.updates or 0) >= 1, "told when the prices change")
	noAddonErrors(s)
end)

test("GoingOnceAPI gives each house's price apart", function()
	local s = scanned()
	local got = {}
	s.sim.run(function()
		local api = s.G.GoingOnceAPI
		got.price, got.seen, got.listed = api.GetPrice(2589)
		got.neutral = api.GetPrice(2589, "Neutral")
		got.house = api.GetHouse()
	end)
	eq(got.price, 50, "the open house's price")
	ok(got.seen, "when it was seen")
	eq(got.listed, 40, "how many listed")
	eq(got.neutral, nil, "nothing for a house not visited")
	eq(got.house, "Horde", "the open house")
	noAddonErrors(s)
end)

test("a read of the Buy column updates that item's price", function()
	local s = scanned()
	s.server.commodities[118].tiers[1].unitPrice = 8 * SILVER
	s:hoverButton(118)
	eq(s:house("Horde").price[118], 8 * SILVER, "the read's price")
	noAddonErrors(s)
end)

---------------------------------------------------------------------------------------------------------------
-- Selling: the Post list
---------------------------------------------------------------------------------------------------------------

local BAGS = {
	{ itemID = 118, count = 3 },
	{ itemID = 118, count = 2 },
	{ itemID = 2001 },
	{ itemID = 2001 },
	{ itemID = 2589, count = 20 },
	{ itemID = 4000, name = "Soulbound Ring", bound = true },
}

local function selling(opts)
	opts = opts or {}
	opts.spec = opts.spec or {}
	opts.spec.bags = opts.spec.bags or BAGS
	opts.spec.browsePage = opts.spec.browsePage or 3
	local s = scanned(opts)
	s:openSell()
	return s
end

test("the Post list shows what the auction house takes from your bags, most valuable first", function()
	local s = selling()
	ok(s.G.GoingOnceSellList:IsVisible(), "shown beside the Sell tab")
	eq(s:sellNames(), "Test Sword x2, Minor Healing Potion x5, Linen Cloth x20", "rows")
	eq(plain(s:sellRow(118).Price:GetText()), "10s", "the potion's price from the scan")
	s.sim:click(s.G.AuctionHouseFrame.BuyTab)
	s.server:tick(0.2)
	ok(not s.G.GoingOnceSellList:IsVisible(), "hidden on the Buy tab")
	noAddonErrors(s)
end)

test("the Post list uses the auction house title bar and row hover, including over Post", function()
	local s = selling()
	local panel = s.G.GoingOnceSellList
	eq(panel:GetTitleText():GetText(), "Sell from your bags", "title in the panel's own title bar")
	local row = s:sellRow(118)
	eq(row.HighlightTexture:GetAtlas(), "auctionhouse-ui-row-highlight", "native row hover artwork")
	eq(row:GetHeight(), 20, "auction list row height")
	ok(not row.HighlightTexture:IsShown(), "idle row")
	s.sim:hover(row)
	ok(row.HighlightTexture:IsShown(), "hovering the item highlights its row")
	s.sim:hover(row.Post)
	ok(row.HighlightTexture:IsShown(), "hovering Post still highlights its row")
	s.sim:hover(s:sellRow(2001))
	ok(not row.HighlightTexture:IsShown(), "leaving clears the previous row")
	noAddonErrors(s)
end)

test("the Post list matches the built-in Sell scrollbar and keeps the side handle clear", function()
	local s = selling()
	local auction = s.G.AuctionHouseFrame
	local native = auction.ItemSellList
	local panel = s.G.GoingOnceSellList
	local bar = panel.ScrollBox.registeredScrollBar
	ok(bar:IsVisible() and bar.Track:IsVisible(), "the track stays visible when all items fit")
	ok(not bar.Back:IsEnabled() and not bar.Forward:IsEnabled(), "both arrows are disabled")
	local grip = panel.ResizeGrip
	local handle
	for _, region in ipairs({ grip:GetRegions() }) do
		if region:GetAtlas() == "lootroll-resizehandle" then
			handle = region
		end
	end
	ok(handle and handle:IsVisible(), "the side handle is visible before hovering")
	local _, handleY = handle:GetCenter()
	eq(handleY, select(2, panel:GetCenter()), "handle halfway down the side")
	ok(handle:GetHeight() > handle:GetWidth() and handle:GetLeft() >= grip:GetLeft(), "vertical grip inside its button")
	for _, width in ipairs({ 300, 380 }) do
		s.sim.run(function()
			panel:SetWidth(width)
		end)
		eq(
			panel:GetRight() - panel.ScrollBox:GetRight(),
			auction:GetRight() - native.ScrollBox:GetRight(),
			"row gutter"
		)
		eq(panel:GetRight() - bar.Back:GetRight(), auction:GetRight() - native.ScrollBar.Back:GetRight(), "arrow inset")
		eq(bar.Back:GetTop(), native.ScrollBar.Back:GetTop(), "upper arrows line up")
		eq(bar.Forward:GetBottom(), native.ScrollBar.Forward:GetBottom(), "lower arrows line up")
		eq(bar.Track:GetHeight(), native.ScrollBar.Track:GetHeight(), "track length")
		eq(bar.Track:GetWidth(), native.ScrollBar.Track:GetWidth(), "track width")
		ok(bar.Back:GetRight() < grip:GetLeft(), "the resize button is clear of the scrollbar")
	end
	noAddonErrors(s)
end)

test("the Post list can be dragged wider and remembers the width on the next login", function()
	local s = selling()
	local panel = s.G.GoingOnceSellList
	local grip = panel.ResizeGrip
	local left, height = panel:GetLeft(), panel:GetHeight()
	local row = s:sellRow(118)
	local postLeft = row.Post:GetLeft()
	local function dragBy(delta)
		s.sim.mouseX = panel:GetRight() * panel:GetEffectiveScale()
		s.sim.run(function()
			grip:GetScript("OnDragStart")(grip)
		end)
		s.sim.mouseX = s.sim.mouseX + delta * panel:GetEffectiveScale()
		s.server:tick(0.1)
		s.sim.run(function()
			grip:GetScript("OnDragStop")(grip)
		end)
	end
	eq(panel:GetWidth(), 300, "default width")
	dragBy(80)
	eq(panel:GetWidth(), 380, "widened with the mouse")
	eq(panel:GetLeft(), left, "still docked")
	eq(panel:GetHeight(), height, "only the width changes")
	eq(s:sellRow(118).Post:GetLeft(), postLeft + 80, "the extra space goes to the row")
	local restored = selling({ saved = s.sim:savedState() })
	eq(restored.G.GoingOnceSellList:GetWidth(), 380, "restored after login")
	dragBy(10000)
	ok(panel:GetRight() <= s.G.UIParent:GetRight(), "the grip stays on screen")
	dragBy(-10000)
	eq(panel:GetWidth(), 300, "can return to the original size")
	noAddonErrors(s)
	noAddonErrors(restored)
end)

test("the Post list uses background and scrollbar artwork shipped with Forever", function()
	local bags, reagents = {}, {}
	for i = 1, 16 do
		bags[i] = { itemID = 3000 + i }
		reagents[i] = { itemID = 4000 + i }
	end
	local s = selling({ spec = { bags = bags, reagentBag = reagents } })
	local scrollBox = s.G.GoingOnceSellList.ScrollBox
	local _, inset = scrollBox:GetPoint(1)
	local background = inset.Bg:GetAtlas()
	eq(background, "auctionhouse-background-sell-right", "show only the sell list's region of the texture sheet")
	ok(s.G.C_Texture.GetAtlasInfo(background), "sell background exists in the client")
	local bar = scrollBox.registeredScrollBar
	for _, part in ipairs({ "Begin", "Middle", "End" }) do
		local texture = bar.Track[part]
		local atlas = texture and texture:GetAtlas()
		ok(atlas and s.G.C_Texture.GetAtlasInfo(atlas), "missing scrollbar track artwork for " .. part)
	end
	s.sim.run(function()
		bar:SetScrollPercentage(1, true)
	end)
	s.server:tick(0.1)
	ok(scrollBox:GetDerivedScrollOffset() > 0, "the scrollbar moves the sell list")
	s:sellRow(4016)
	noAddonErrors(s)
end)

-- Patrick's Aquamarine and Dream Dust sat in his reagent bag and were missing from the list (2026-12-08).
test("the Post list takes in the reagent bag, and a trade good's count adds up both bags", function()
	local reagents = { { itemID = 2589, count = 19 }, { itemID = 7909, name = "Aquamarine", commodity = true } }
	local s = selling({ spec = { reagentBag = reagents } })
	eq(s:sellNames(), "Test Sword x2, Minor Healing Potion x5, Linen Cloth x39, Aquamarine", "rows")
	s:hoverPost(2589)
	s:clickPost(2589)
	s:clickPost(2589)
	eq(s.server:last("PostCommodity").args[3], 39, "posted every one from both bags")
	s.server:tick(1)
	eq(s:sellNames(), "Test Sword x2, Minor Healing Potion x5, Aquamarine", "the cloth left the list")
	noAddonErrors(s)
end)

test("resting on Post reads the price; one click posts every trade good you carry at the cheapest", function()
	local s = selling()
	s:hoverPost(118)
	eq(s.server:last("SendSearchQuery").args[1].itemID, 118, "read the potion")
	ok(s:tooltip():find("Posts 5 at 10s each (50s).", 1, true), "tooltip: " .. s:tooltip())
	ok(s:tooltip():find("8 Hours, deposit", 1, true), "duration and deposit: " .. s:tooltip())
	s:clickPost(118, 0.15)
	local post = s.server:last("PostCommodity")
	ok(post and post.hardware, "posted from the click")
	eq(post.args[2], 2, "the Sell tab's duration")
	eq(post.args[3], 5, "all five")
	eq(post.args[4], 10 * SILVER, "at the cheapest")
	eq(s:postLabel(118), "Posted", "flash")
	ok(s:chat():find("posted 5 .*Minor Healing Potion.* at 10s each %(50s%), 8 hours%."), "chat: " .. s:chat())
	s.server:tick(1)
	for _, frame in ipairs(s:sellFrames()) do
		ok(frame.row.itemID ~= 118, "the potions left the list")
	end
	noAddonErrors(s)
end)

-- A player had 10 of one bag to sell and could only post them a click each (2026-12-09).
test("a Ctrl-click posts every copy of an item, an auction each, and the button counts them up", function()
	local s = selling()
	s:hoverPost(2001)
	ok(s:tooltip():find("Posts one of your 2 for 2g.", 1, true), "a click posts one: " .. s:tooltip())
	ok(
		s:tooltip():find("Right-click Post to choose how many, or Ctrl-click to post all 2.", 1, true),
		"says how to post more: " .. s:tooltip()
	)
	s.sim.modifiers.ctrl = true
	s:clickPost(2001, 0)
	s.sim.modifiers.ctrl = nil
	local post = s.server:last("PostItem")
	ok(post and post.hardware, "posted from the click")
	eq(post.args[3], 2, "both")
	eq(post.args[5], 2 * GOLD, "at the cheapest buyout")
	eq(s:postLabel(2001), "0/2", "none up yet")
	s:tickUntil(function()
		return s:postLabel(2001) ~= "0/2"
	end)
	eq(s:postLabel(2001), "1/2", "the first is up")
	ok(not s:sellRow(118).Post:IsEnabled(), "nothing else posts meanwhile")
	s.server:tick(1)
	ok(s:chat():find("posted 2 .*Test Sword.* at 2g each %(4g%), 8 hours%."), "chat: " .. s:chat())
	eq(s:sellNames(), "Minor Healing Potion x5, Linen Cloth x20", "both left the list")
	noAddonErrors(s)
end)

test("a click posts one copy of an item", function()
	local s = selling()
	s:hoverPost(2001)
	s:clickPost(2001, 1)
	eq(s.server:last("PostItem").args[3], 1, "one")
	ok(s:chat():find("posted .*Test Sword.* for 2g, 8 hours%."), "chat: " .. s:chat())
	eq(plain(s:sellRow(2001).Name:GetText()), "Test Sword", "one left")
	noAddonErrors(s)
end)

test("copies the auction house stops partway are posted up to there, and chat says so", function()
	local bags = { { itemID = 2001 }, { itemID = 2001 }, { itemID = 2001 } }
	local s = selling({ spec = { bags = bags, multisellStop = 1 }, saved = { GoingOnceDB = { announce = false } } })
	s:hoverPost(2001)
	s.sim.modifiers.ctrl = true
	s:clickPost(2001, 1.5)
	s.sim.modifiers.ctrl = nil
	ok(
		s:chat():find("posted 1 of 3 .*Test Sword.* at 2g each %(2g%), 8 hours%. The auction house stopped there%."),
		"says so with chat lines off: " .. s:chat()
	)
	eq(plain(s:sellRow(2001).Name:GetText()), "Test Sword x2", "the rest is still there")
	eq(s:postLabel(2001), "Post", "and can be posted again")
	noAddonErrors(s)
end)

test("copies are counted up from the bags whatever events the server sends", function()
	local bags = { { itemID = 2001 }, { itemID = 2001 }, { itemID = 2001 } }
	local s = selling({ spec = { bags = bags, multisell = "once" } })
	s:hoverPost(2001)
	s.sim.modifiers.ctrl = true
	s:clickPost(2001, 0)
	s.sim.modifiers.ctrl = nil
	s:tickUntil(function()
		return s:postLabel(2001) ~= "0/3"
	end)
	eq(s:postLabel(2001), "1/3", "counted from the bags")
	s.server:tick(1)
	ok(s:chat():find("posted 3 .*Test Sword.* at 2g each %(6g%)"), "all three: " .. s:chat())
	local s2 = selling({ spec = { bags = deepcopy(bags), multisell = "created", multisellStop = 2 } })
	s2:hoverPost(2001)
	s2.sim.modifiers.ctrl = true
	s2:clickPost(2001, 1)
	s2.sim.modifiers.ctrl = nil
	eq(s2:postLabel(2001), "2/3", "waits for the third")
	s2.server:tick(10)
	ok(s2:chat():find("posted 2 of 3 .* The rest got no answer: check your auctions%."), "chat: " .. s2:chat())
	noAddonErrors(s)
	noAddonErrors(s2)
end)

-- Patrick asked for posting to work as buying does (2026-12-10): a click posts one, a right-click chooses how many.
test("a right-click chooses how many a click posts, for items and trade goods", function()
	local bags = { { itemID = 2001 }, { itemID = 2001 }, { itemID = 2001 }, { itemID = 2589, count = 20 } }
	local s = selling({ spec = { bags = bags } })
	s:hoverPost(2001)
	s.sim:click(s:sellRow(2001).Post, "RightButton")
	s.server:tick(0.1)
	eq(s.server:count("PostItem"), 0, "a right-click posts nothing")
	local box = s:amountBox()
	eq(box:GetText(), "1", "a click's own amount to start with")
	ok(s:tooltip():find("How many to post", 1, true), "the box says what it is for: " .. s:tooltip())
	box:SetText("2")
	s:pressEnter(box)
	eq(s:postLabel(2001), "Post (2)", "the button shows it")
	ok(s:tooltip():find("Posts 2 at 2g each (4g).", 1, true), "and so does its tooltip: " .. s:tooltip())
	s:clickPost(2001, 1)
	eq(s.server:last("PostItem").args[3], 2, "posted two")
	s.server:tick(0.5)
	eq(plain(s:sellRow(2001).Name:GetText()), "Test Sword", "one left")
	eq(s:postLabel(2001), "Post (1)", "the amount stays, up to what is left")
	s:hoverPost(2589)
	ok(s:tooltip():find("Posts 20 at", 1, true), "a trade good still posts every one: " .. s:tooltip())
	s.sim:click(s:sellRow(2589).Post, "RightButton")
	s.server:tick(0.1)
	box = s:amountBox()
	eq(box:GetText(), "20", "starts at all of them")
	box:SetText("5")
	s:pressEnter(box)
	eq(s:postLabel(2589), "Post (5)", "five")
	s:clickPost(2589)
	s:clickPost(2589, 0.4)
	eq(s.server:last("PostCommodity").args[3], 5, "posted five, after the vendor-price click")
	noAddonErrors(s)
end)

test("not enough gold for every copy's deposit: a right-click chooses fewer", function()
	local bags = { { itemID = 2001 }, { itemID = 2001 }, { itemID = 2001 } }
	-- Deposits are 100c a copy at 8 hours in the fake.
	local s = selling({ spec = { bags = bags, money = 250 } })
	s:hoverPost(2001)
	s.sim:click(s:sellRow(2001).Post, "RightButton")
	s.server:tick(0.1)
	local box = s:amountBox()
	box:SetText("3")
	s:pressEnter(box)
	s:hoverPost(2001)
	ok(s:tooltip():find("You don't have enough gold for the deposit.", 1, true), "says so: " .. s:tooltip())
	ok(s:tooltip():find("Right-click Post to choose fewer.", 1, true), "and what to do: " .. s:tooltip())
	s:clickPost(2001)
	eq(s.server:count("PostItem"), 0, "a click posts nothing")
	s.sim:click(s:sellRow(2001).Post, "RightButton")
	s.server:tick(0.1)
	box = s:amountBox()
	box:SetText("2")
	s:pressEnter(box)
	s:clickPost(2001, 1)
	eq(s.server:last("PostItem").args[3], 2, "two fit")
	noAddonErrors(s)
end)

-- A player saw rows jump around while selling (2026-12-09): each post rebuilt the list and sorted it by prices read
-- since it opened.
test("the Post list keeps its order while you post, and sorts again when the Sell tab opens", function()
	local s = selling()
	eq(s:sellNames(), "Test Sword x2, Minor Healing Potion x5, Linen Cloth x20", "most valuable first")
	s.server.commodities[118].tiers[1].unitPrice = 1 * GOLD
	s:hoverPost(118)
	eq(plain(s:sellRow(118).Price:GetText()), "1g", "the potions read at 5g in all")
	s:hoverPost(2001)
	s:clickPost(2001, 1)
	eq(s:sellNames(), "Test Sword, Minor Healing Potion x5, Linen Cloth x20", "nothing moved")
	s.sim:click(s.G.AuctionHouseFrame.BuyTab)
	s.server:tick(0.2)
	s:openSell()
	eq(s:sellNames(), "Minor Healing Potion x5, Test Sword, Linen Cloth x20", "sorted by the new prices")
	noAddonErrors(s)
end)

test("a post below what a vendor pays needs a second click", function()
	local s = selling()
	s:hoverPost(2589)
	eq(s:postLabel(2589), "Post", "label")
	ok(s:tooltip():find("A vendor pays more (1s each). Click twice to post.", 1, true), "warns: " .. s:tooltip())
	s:clickPost(2589)
	eq(s.server:count("PostCommodity"), 0, "the first click only arms")
	eq(s:postLabel(2589), "50c", "the price to confirm")
	s:clickPost(2589)
	eq(s.server:count("PostCommodity"), 1, "the second posts")
	noAddonErrors(s)
end)

test("a post the server wants confirmed waits for the second click, not Blizzard's dialog", function()
	local s = selling({ spec = { postWarning = true } })
	s:hoverPost(118)
	s:clickPost(118)
	eq(s:postLabel(118), "Confirm", "asks")
	ok(s:tooltip():find("weekly maintenance", 1, true), "says why: " .. s:tooltip())
	eq(
		s.G.AuctionHouseFrame:IsEventRegistered("AUCTION_HOUSE_POST_WARNING"),
		false,
		"Blizzard's frame does not show its dialog for this post"
	)
	eq(s.G.StaticPopup_FindVisible("AUCTION_HOUSE_POST_WARNING"), nil, "no dialog")
	s:clickPost(118)
	eq(s.server:count("ConfirmPostCommodity"), 1, "confirmed by the click")
	ok(s:chat():find("posted 5", 1, true), "posted: " .. s:chat())
	eq(s.G.AuctionHouseFrame:IsEventRegistered("AUCTION_HOUSE_POST_WARNING"), true, "Blizzard's frame listens again")
	noAddonErrors(s)
end)

test("a refused post says nothing was posted", function()
	local s = selling({ spec = { postRefuse = 2 } })
	s:hoverPost(118)
	s:clickPost(118)
	ok(s:chat():find("refused that auction", 1, true), "says so: " .. s:chat())
	ok(s:chat():find("Nothing was posted", 1, true), "nothing posted")
	eq(s:postLabel(118), "Post", "button back")
	noAddonErrors(s)
end)

test("an item none of which is listed posts at the last price seen, or asks for your own", function()
	local bags = {
		{ itemID = 4001, name = "Rare Find" },
		{ itemID = 4002, name = "Odd Trinket" },
	}
	local s = selling({ spec = { bags = bags } })
	local _, key = s:house("Horde")
	local house = s.G.GoingOncePrices.houses[key]
	house.price[4001], house.seen[4001], house.listed[4001] = 3 * GOLD, s.G.GetServerTime() - 7200, 1
	s:hoverPost(4001)
	ok(s:tooltip():find("None listed now: the last price seen here, 2 h ago.", 1, true), "tooltip: " .. s:tooltip())
	s:clickPost(4001)
	eq(s.server:last("PostItem").args[5], 3 * GOLD, "posted at the price seen")
	s:hoverPost(4002)
	ok(not s:sellRow(4002).Post:IsEnabled(), "nothing to post at")
	ok(s:tooltip():find("Set your own in the Sell tab", 1, true), "says how: " .. s:tooltip())
	noAddonErrors(s)
end)

-- Forever lists several items at one price in one row, with one item's buyout (330 Red Mageweave Bags in 12 rows,
-- 2026-12-07).
local BAG_ITEM = {
	itemID = 4005,
	name = "Red Mageweave Bag",
	auctions = {
		{ id = 701, buyout = 18555, quantity = 24 },
		{ id = 702, buyout = 19200, quantity = 89 },
		{ id = 703, buyout = 21500, quantity = 4, own = true },
	},
}

local function withBagItem()
	local items = deepcopy(SPEC.items)
	items[#items + 1] = deepcopy(BAG_ITEM)
	return items
end

test("a row of several items at one price is priced per item, for posts and the prices kept", function()
	local s = selling({ spec = { items = withBagItem(), bags = { { itemID = 4005 }, { itemID = 4005 } } } })
	eq(s:house("Horde").price[4005], 18555, "the scan's price")
	s:hoverPost(4005)
	ok(s:tooltip():find("Posts one of your 2 for 1g 85s 55c.", 1, true), "tooltip: " .. s:tooltip())
	local house = s:house("Horde")
	eq(house.price[4005], 18555, "the read's price is one item's")
	eq(house.low[4005], 18555, "and so is the day's low")
	eq(house.listed[4005], 117, "every item counted")
	s:clickPost(4005, 1)
	eq(s.server:last("PostItem").args[5], 18555, "posted at one item's price")
	noAddonErrors(s)
end)

-- Patrick asked for the tooltips to follow the price a hover read finds (2026-12-10).
test("the Post list's tooltips show the price a hover read finds, even one held by the request limit", function()
	local s = selling()
	s.server.commodities[118].tiers = { { unitPrice = 12 * SILVER, quantity = 7 } }
	s.server.throttleReady = false
	s.sim:hover(s:sellRow(118))
	s.server:tick(0.5)
	ok(s:tooltipLines():find("Horde AH 1m, 5 listed = 10s", 1, true), "the scan's price first: " .. s:tooltipLines())
	s.server.throttleReady = true
	s.server:fire("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
	s.server:tick(0.6)
	eq(plain(s:sellRow(118).Price:GetText()), "12s", "the row")
	ok(s:tooltipLines():find("Horde AH 1m, 7 listed = 12s / ", 1, true), "the item's tooltip: " .. s:tooltipLines())
	ok(s:tooltipLines():find("Listed now = 7 / 12s = 7", 1, true), "with the listings: " .. s:tooltipLines())
	s.sim:leave()
	s.server:tick(31)
	s.server.items["2001:0:0:0"].auctions = { { id = 113, buyout = 27000 } }
	s.sim:hover(s:sellRow(2001).Post)
	s.server:tick(0.02)
	ok(s:tooltip():find("Click to check the price first.", 1, true), "before the read: " .. s:tooltip())
	s.server:tick(0.6)
	ok(s:tooltip():find("Posts one of your 2 for 2g 70s.", 1, true), "the Post button's tooltip: " .. s:tooltip())
	noAddonErrors(s)
end)

-- Patrick saw a row's tooltip keep the old price after the read (2026-12-10), though the redraw works here: it went
-- by who owned the tooltip, so anything that took it meanwhile left the old price up.
test("a read redraws the tooltip of the row under the mouse, whoever holds the tooltip by then", function()
	local s = selling()
	s.server.commodities[118].tiers = { { unitPrice = 12 * SILVER, quantity = 7 } }
	s.server.throttleReady = false
	s.sim:hover(s:sellRow(118))
	s.server:tick(0.5)
	s.sim.run(function()
		s.G.GameTooltip:SetOwner(s.G.UIParent, "ANCHOR_NONE")
		s.G.GameTooltip:AddLine("Not the row's")
		s.G.GameTooltip:Show()
	end)
	s.server.throttleReady = true
	s.server:fire("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
	s.server:tick(0.6)
	eq(s.G.GameTooltip:GetOwner(), s:sellRow(118), "the row's again")
	ok(s:tooltipLines():find("Horde AH 1m, 7 listed = 12s", 1, true), "at the new price: " .. s:tooltipLines())
	local log = table.concat(s.sim:savedState().GoingOnceDB.log, "\n")
	ok(log:find("sell tip 118:0:0:0 UIParent", 1, true), "logged who held it:\n" .. log)
	noAddonErrors(s)
end)

test("the Post list's tooltips list the cheapest listings the read found", function()
	local s = selling({ spec = { items = withBagItem(), bags = { { itemID = 4005 }, { itemID = 118, count = 3 } } } })
	s:hoverPost(4005)
	local lines = s:tooltipLines()
	ok(lines:find("Listed now = 117 / 1g 85s 55c = 24 / 1g 92s = 89 / 2g 15s = 4 (yours)", 1, true), "items: " .. lines)
	s.sim:hover(s:sellRow(4005))
	s.server:tick(0.1)
	ok(s:tooltipLines():find("Listed now = 117", 1, true), "under the item's own tooltip too: " .. s:tooltipLines())
	s.server.commodities[118].tiers[2] = { unitPrice = 12 * SILVER, quantity = 4, own = 1 }
	s:hoverPost(118)
	lines = s:tooltipLines()
	ok(lines:find("Listed now = 9 / 10s = 5 / 12s = 4 (1 yours)", 1, true), "trade goods: " .. lines)
	noAddonErrors(s)
end)

-- Patrick's case (2026-12-08): 3 listed at 70s, the rest at 1g 50s. Here 3 potions at 7s under 40 at 15s.
local function fewCheapPotions(s)
	s.server.commodities[118].tiers =
		{ { unitPrice = 7 * SILVER, quantity = 3 }, { unitPrice = 15 * SILVER, quantity = 40 } }
end

-- Whether the text is in the warning orange.
local function isOrange(s, text)
	return text:find("|c" .. s.G.ORANGE_FONT_COLOR:GenerateHexColor(), 1, true) ~= nil
end

test("Post skips a few cheap listings under a jump in price, and says so", function()
	local s = selling()
	fewCheapPotions(s)
	s:hoverPost(118)
	local tip = s:tooltip()
	ok(tip:find("Posts 5 at 15s each (75s).", 1, true), "at the price above the jump: " .. tip)
	ok(tip:find("Skips the 3 listed at 7s: too few to set the price.", 1, true), "says what it skips: " .. tip)
	ok(tip:find("Shift-click Post to post at 7s instead.", 1, true), "and the other click: " .. tip)
	local price = s:sellRow(118).Price:GetText()
	eq(plain(price), "15s", "the row shows what a click posts at")
	ok(not isOrange(s, price), "no warning")
	s:clickPost(118, 0.15)
	eq(s.server:last("PostCommodity").args[4], 15 * SILVER, "posted at 15s")
	noAddonErrors(s)
end)

test("a Shift-click posts at the few cheap listings' price instead", function()
	local s = selling()
	fewCheapPotions(s)
	s:hoverPost(118)
	s.sim:hover(s:sellRow(118))
	s.server:tick(0.2)
	ok(s:tooltip():find("Skips the 3 listed at 7s", 1, true), "the row's tooltip says it too: " .. s:tooltip())
	s.sim.modifiers.shift = true
	s:clickPost(118, 0.15)
	s.sim.modifiers.shift = nil
	eq(s.server:last("PostCommodity").args[4], 7 * SILVER, "posted at 7s")
	noAddonErrors(s)
end)

test("with skipping off, Post uses the cheapest and warns; Shift-click posts above the jump", function()
	local s = selling({ saved = { GoingOnceDB = { postAboveFew = false } } })
	fewCheapPotions(s)
	s:hoverPost(118)
	local tip = s:tooltip()
	ok(tip:find("Posts 5 at 7s each (35s).", 1, true), "at the cheapest: " .. tip)
	ok(tip:find("Only 3 listed at 7s, the rest from 15s: it may sell for more.", 1, true), "warns: " .. tip)
	ok(tip:find("Shift-click Post to post at 15s instead.", 1, true), "and the other click: " .. tip)
	local price = s:sellRow(118).Price:GetText()
	eq(plain(price), "7s", "the row shows 7s")
	ok(isOrange(s, price), "in orange")
	s.sim.modifiers.shift = true
	s:clickPost(118, 0.15)
	s.sim.modifiers.shift = nil
	eq(s.server:last("PostCommodity").args[4], 15 * SILVER, "posted at 15s")
	noAddonErrors(s)
end)

test("Post goes by the cheapest when the cheap ones are many, or the jump small", function()
	local s = selling()
	s.server.commodities[118].tiers =
		{ { unitPrice = 7 * SILVER, quantity = 3 }, { unitPrice = 15 * SILVER, quantity = 5 } }
	s:hoverPost(118)
	ok(s:tooltip():find("Posts 5 at 7s each (35s). / The cheapest listed now.", 1, true), "3 of 8: " .. s:tooltip())
	s.sim:leave()
	s.server:tick(31)
	s.server.commodities[118].tiers =
		{ { unitPrice = 14 * SILVER, quantity = 3 }, { unitPrice = 15 * SILVER, quantity = 40 } }
	s:hoverPost(118)
	ok(
		s:tooltip():find("Posts 5 at 14s each (70s). / The cheapest listed now.", 1, true),
		"14s to 15s: " .. s:tooltip()
	)
	ok(not s:tooltip():find("Shift-click", 1, true), "no other price")
	noAddonErrors(s)
end)

test("gear skips a few cheap listings too, and the setting changes it at once", function()
	local items = deepcopy(SPEC.items)
	items[#items + 1] = {
		itemID = 4006,
		name = "Test Cloak",
		auctions = { { id = 801, buyout = 70 * SILVER }, { id = 802, buyout = 150 * SILVER, quantity = 9 } },
	}
	local s = selling({ spec = { items = items, bags = { { itemID = 4006 } } } })
	s:hoverPost(4006)
	ok(s:tooltip():find("Posts it for 1g 50s. / Skips the 1 listed at 70s", 1, true), "above it: " .. s:tooltip())
	s.sim.run(function()
		s.G.Settings.GetSetting("GoingOnce_postAboveFew"):SetValue(false)
	end)
	local price = s:sellRow(4006).Price:GetText()
	eq(plain(price), "70s", "the cheapest once skipping is off")
	ok(isOrange(s, price), "in orange")
	ok(s:tooltip():find("Only 1 listed at 70s, the rest from 1g 50s", 1, true), "warns: " .. s:tooltip())
	s:clickPost(4006, 1)
	eq(s.server:last("PostItem").args[5], 70 * SILVER, "posted at 70s")
	noAddonErrors(s)
end)

test("a Shift-click below what a vendor pays arms, and the next click posts at that price", function()
	local s = selling()
	s.server.commodities[2589].tiers = { { unitPrice = 50, quantity = 3 }, { unitPrice = 2 * SILVER, quantity = 40 } }
	s:hoverPost(2589)
	ok(s:tooltip():find("Posts 20 at 2s each (40s).", 1, true), "above the jump and the vendor: " .. s:tooltip())
	s.sim.modifiers.shift = true
	s:clickPost(2589, 0.2)
	s.sim.modifiers.shift = nil
	eq(s.server:count("PostCommodity"), 0, "only armed")
	eq(s:postLabel(2589), "50c", "the button shows the price it posts at")
	ok(s:tooltip():find("Posts 20 at 50c each (10s).", 1, true), "and so does its tooltip: " .. s:tooltip())
	s:clickPost(2589, 0.15)
	eq(s.server:last("PostCommodity").args[4], 50, "the next click posts at 50c")
	noAddonErrors(s)
end)

-- Blizzard's Create Auction button is greyed out while any request is unanswered, and a scan's pages kept it so; a
-- player found the scan in the way of posting (2026-12-08).
test("the scan pauses while the Sell tab is open, so posting never waits for it, and goes on after", function()
	local s = selling({ spec = bigScan() })
	ok(s:status():find("^Scan paused at %d+ items while you sell%. Click to go on%.$"), "paused: " .. s:status())
	-- A page asked for before the tab opened still comes.
	s.server:tick(1)
	local pages = s.server:countOurs("RequestMoreBrowseResults")
	s:hoverPost(118, 0.8)
	s:clickPost(118, 1.2)
	ok(s:chat():find("posted 5", 1, true), "posted: " .. s:chat())
	s.server:tick(5)
	eq(s.server:countOurs("RequestMoreBrowseResults"), pages, "no page while the Sell tab is open")
	s.sim:click(s.G.AuctionHouseFrame.BuyTab)
	s.server:tick(4)
	ok(s:status():find("Horde auction house prices: 240 items", 1, true), "the scan finished: " .. s:status())
	noAddonErrors(s)
end)

test("on the Sell tab a click lets the scan go on there, until the tab opens again", function()
	-- 720 rows, twelve pages: more than the test lets it ask for.
	local s = selling({ spec = bigScan(712) })
	ok(s:status():find("while you sell", 1, true), "paused: " .. s:status())
	s.sim:click(s.G.GoingOnceScanStatus)
	s.server:tick(1.2)
	ok(s:status():find("^Scanning the Horde auction house: %d+ items%. Click to pause%.$"), "goes on: " .. s:status())
	local before = s.server:countOurs("RequestMoreBrowseResults")
	s.sim:click(s.G.AuctionHouseFrame.BuyTab)
	s.server:tick(0.6)
	s:openSell()
	ok(s:status():find("while you sell", 1, true), "paused again: " .. s:status())
	s.server:tick(1)
	local pages = s.server:countOurs("RequestMoreBrowseResults")
	ok(pages > before, "it went on in between")
	s.server:tick(5)
	eq(s.server:countOurs("RequestMoreBrowseResults"), pages, "and then waits")
	noAddonErrors(s)
end)

test("the scan on open waits while the Sell tab is open, and starts once it closes", function()
	local s = open({ noSearch = true, spec = PAGED })
	s:openSell()
	s.server:tick(2)
	eq(s.server:count("SendBrowseQuery"), 0, "no search on the Sell tab")
	eq(s:status(), "Scan paused while you sell. Click to go on.", "says so")
	s.sim:click(s.G.AuctionHouseFrame.BuyTab)
	s.server:tick(2)
	ok(s:status():find("Horde auction house prices: 8 items", 1, true), "scanned: " .. s:status())
	noAddonErrors(s)
end)

-- Blizzard's frame hides before AUCTION_HOUSE_CLOSED when the player closes it, and the Sell tab hides with it.
test("closing the auction house on the Sell tab asks for no more pages", function()
	local s = selling({ spec = bigScan() })
	s.server:tick(1)
	local pages = s.server:countOurs("RequestMoreBrowseResults")
	s.sim.run(function()
		s.G.HideUIPanel(s.G.AuctionHouseFrame)
	end)
	s.server:tick(1)
	eq(s.server:countOurs("RequestMoreBrowseResults"), pages, "no page as it closes")
	s.server:fire("AUCTION_HOUSE_CLOSED")
	s.server:tick(0.2)
	noAddonErrors(s)
end)

test("prices saved by a test build of 1.3.0 lose their day lows and history, and each house scans again", function()
	local saved = {
		GoingOncePrices = {
			version = 1,
			houses = {
				["xx normal Horde"] = {
					scanned = 1,
					scannedItems = 1,
					seen = { [4005] = 1 },
					price = { [4005] = 208 },
					listed = { [4005] = 117 },
					day = { [4005] = 1 },
					low = { [4005] = 208 },
					most = { [4005] = 117 },
					history = { [4005] = "0,208,117" },
				},
			},
		},
	}
	local s = open({ noSearch = true, shift = true, saved = saved })
	eq(s.sim:savedState().GoingOncePrices.version, 2, "upgraded")
	local house = s:house("Horde")
	eq(house.low[4005], nil, "the day's low is gone")
	eq(house.history[4005], nil, "and the history")
	eq(house.scanned, nil, "the house scans on its next visit")
	eq(house.price[4005], 208, "the latest price stays until then")
	noAddonErrors(s)
end)

test("the Post list can be turned off", function()
	local s = selling({ saved = { GoingOnceDB = { sellList = false } } })
	ok(not s.G.GoingOnceSellList:IsVisible(), "not shown")
	s.sim.run(function()
		s.G.Settings.GetSetting("GoingOnce_sellList"):SetValue(true)
	end)
	s.server:tick(0.1)
	ok(s.G.GoingOnceSellList:IsVisible(), "shown once turned on")
	noAddonErrors(s)
end)

test("junk stays off the Post list until the setting is turned off", function()
	local bags = deepcopy(BAGS)
	bags[#bags + 1] = { itemID = 4007, name = "Broken Fang", commodity = true, quality = 0 }
	local s = selling({ spec = { bags = bags } })
	eq(s:sellNames(), "Test Sword x2, Minor Healing Potion x5, Linen Cloth x20", "no junk")
	s.sim.run(function()
		s.G.Settings.GetSetting("GoingOnce_hideJunk"):SetValue(false)
	end)
	s.server:tick(0.1)
	eq(s:sellNames(), "Test Sword x2, Minor Healing Potion x5, Linen Cloth x20, Broken Fang", "shown with it off")
	noAddonErrors(s)
end)

---------------------------------------------------------------------------------------------------------------
-- The Shopping list for tracked recipes, and the craft cost in the tracker's menu
---------------------------------------------------------------------------------------------------------------

local ROBE, BAG, ROD = 18401, 18402, 18403

local SHOP = {
	money = 100 * GOLD,
	items = {
		{ itemID = 2001, name = "Test Sword", auctions = { { id = 101, buyout = 2 * GOLD } } },
		-- A single item, listed under its item level as Forever does.
		{
			itemID = 7001,
			name = "Golden Rod",
			itemLevel = 20,
			auctions = { { id = 701, buyout = 1 * GOLD }, { id = 702, buyout = 2 * GOLD } },
		},
	},
	commodities = {
		{
			itemID = 14047,
			name = "Runecloth",
			itemLevel = 50,
			tiers = { { unitPrice = 10 * SILVER, quantity = 20 }, { unitPrice = 12 * SILVER, quantity = 100 } },
		},
		{ itemID = 14342, name = "Mooncloth", tiers = { { unitPrice = 90 * SILVER, quantity = 3 } } },
	},
	known = {
		{ itemID = 14341, name = "Rune Thread" },
		{ itemID = 12938, name = "Blood of Heroes", bind = 1 },
		{ itemID = 90001, name = "Test Robe" },
		{ itemID = 90002, name = "Test Bag" },
		{ itemID = 90003, name = "Test Rod" },
	},
	recipes = {
		{ id = ROBE, name = "Test Robe", makes = 90001, reagents = { { 14047, 8 }, { 14341, 2 }, { 12938, 1 } } },
		{ id = BAG, name = "Test Bag", makes = 90002, reagents = { { 14047, 2 }, { 14342, 4 } } },
		{ id = ROD, name = "Test Rod", makes = 90003, reagents = { { 7001, 2 } } },
	},
	tracked = { ROBE },
}

-- The auction house just opened with the Shopping list on. opts.spec changes parts of SHOP, opts.want the crafts by
-- recipe, opts.settings the other settings.
local function shopping(opts)
	opts = opts or {}
	local spec = deepcopy(SHOP)
	for k, v in pairs(opts.spec or {}) do
		spec[k] = v
	end
	local settings = { shoppingList = true, scanOnOpen = false }
	for k, v in pairs(opts.settings or {}) do
		settings[k] = v
	end
	return open({
		noSearch = true,
		spec = spec,
		saved = { GoingOnceDB = settings, GoingOnceCharDB = opts.char or { want = opts.want } },
	})
end

function Session:shopFrames()
	local out = {}
	for _, frame in ipairs(self.G.GoingOnceShoppingList.ScrollBox:GetFrames()) do
		if frame.row and frame:IsShown() then
			out[#out + 1] = frame
		end
	end
	return out
end

function Session:shopRow(itemID)
	for _, frame in ipairs(self:shopFrames()) do
		if frame.row.itemID == itemID then
			return frame
		end
	end
	error("no Shopping row for item " .. itemID, 2)
end

-- The rows top to bottom: "Runecloth 0/8, Mooncloth 1/4".
function Session:shopNames()
	local out = {}
	for _, frame in ipairs(self:shopFrames()) do
		out[#out + 1] = plain(frame.Name:GetText()) .. " " .. plain(frame.Have:GetText())
	end
	return table.concat(out, ", ")
end

function Session:shopLabel(itemID)
	return plain(self:shopRow(itemID).Buy:GetText() or "")
end

function Session:shopShown()
	local view = self.G.GoingOnceShoppingList
	return view ~= nil and view:IsVisible()
end

-- Rests the mouse on the row's button, which reads the item, and clicks it `times` times.
function Session:shopBuy(itemID, times)
	local button = self:shopRow(itemID).Buy
	self.sim:hover(button)
	self.server:tick(0.4)
	for _ = 1, times or 1 do
		self.sim:click(button)
		self.server:tick(0.5)
	end
end

function Session:charDB()
	return self.sim:savedState().GoingOnceCharDB
end

-- One craft of the recipe finished.
function Session:fireCast(recipeID)
	self.server:fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-0-0-0-0-0", recipeID)
	self.server:tick(0.05)
end

test("the Shopping list and craft cost are off until turned on, and then leave nothing behind", function()
	local s = open({ noSearch = true, spec = SHOP })
	s.server:tick(0.3)
	eq(s.G.GoingOnceShoppingToggle, nil, "no button on the auction house")
	eq(s.G.GoingOnceShoppingList, nil, "no list")
	eq(next(s.G.GoingOnceAPI.GetWanted()), nil, "nothing wanted, for other addons")
	s.sim:openProfessions(197)
	eq(s.G.GoingOnceWantBox, nil, "no Want box")
	eq(s:charDB(), nil, "nothing saved for the character")
	eq(s.sim:savedState().GoingOnceDB.shoppingList, false, "off by default")
	eq(s.sim:savedState().GoingOnceDB.craftCost, false, "and so is the cost")
	noAddonErrors(s)
end)

test("the Shopping list opens over Blizzard's list with what tracked recipes still need", function()
	local s = shopping({
		want = { [ROBE] = 2 },
		spec = { tracked = { ROBE, BAG }, bags = { { itemID = 14047, count = 5 } } },
	})
	ok(s:shopShown(), "shown as the auction house opens")
	eq(s:shopNames(), "Runecloth 5/18, Mooncloth 0/4", "what is for sale here, in the tracker's order")
	eq(s:list():GetAlpha(), 0, "Blizzard's list is not seen through it")
	local view = s.G.GoingOnceShoppingList
	eq(view.Elsewhere:GetText(), "From a vendor: 4 Rune Thread. Never for sale: 2 Blood of Heroes.", "the rest")
	eq(s.G.GoingOnceShoppingToggle:GetText(), "Hide shopping list", "the button under it")
	-- The game may announce what it tracks again.
	s.server:fire("TRACKED_RECIPE_UPDATE", ROBE, true)
	s.server:tick(0.1)
	eq(s:shopNames(), "Runecloth 5/18, Mooncloth 0/4", "the count chosen before stays")
	s.sim:click(s.G.AuctionHouseFrame.SellTab)
	s.server:tick(0.2)
	ok(not s:shopShown() and not s.G.GoingOnceShoppingToggle:IsVisible(), "gone on the Sell tab")
	eq(s:list():GetAlpha(), 1, "Blizzard's list is itself again")
	s.sim:click(s.G.AuctionHouseFrame.BuyTab)
	s.server:tick(0.2)
	ok(s:shopShown(), "back with the Buy tab")
	noAddonErrors(s)
end)

test("the Shopping list stays away when nothing is missing", function()
	local s = shopping({ spec = { bags = { { itemID = 14047, count = 20 } } } })
	ok(not s:shopShown(), "not shown: only a vendor's thread and a soulbound reagent are missing")
	ok(not s.G.GoingOnceShoppingToggle:IsVisible(), "nor its button")
	noAddonErrors(s)
end)

test("one click on a Shopping row buys exactly what is missing, and it counts as yours in the mail", function()
	local s = shopping({ want = { [ROBE] = 3 }, spec = { bags = { { itemID = 14047, count = 2 } } } })
	eq(s:shopLabel(14047), "Buy 22", "the missing amount")
	s.sim:hover(s:shopRow(14047).Buy)
	s.server:tick(0.4)
	eq(plain(s:shopRow(14047).Cost:GetText()), "2g 24s", "20 at 10s and 2 at 12s")
	ok(s:tooltip():find("One click buys at this price", 1, true), "tooltip: " .. s:tooltip())
	s.sim:click(s:shopRow(14047).Buy)
	s.server:tick(0.5)
	eq(s.server:last("StartCommoditiesPurchase").args[2], 22, "asked for the missing amount")
	eq(s.server:count("ConfirmCommoditiesPurchase"), 1, "and bought on that click, though it spans two prices")
	eq(s.server.money, 100 * GOLD - 224 * SILVER, "paid")
	eq(s:shopNames(), "Runecloth 24/24", "it counts, in the mailbox")
	s.server:tick(1)
	eq(s:shopLabel(14047), "Done", "nothing more to buy")
	s.sim:click(s:shopRow(14047).Buy)
	s.server:tick(0.5)
	eq(s.server:count("StartCommoditiesPurchase"), 1, "a click on Done buys nothing")
	eq(s:charDB().mail[14047].count, 22, "remembered for the next login")
	noAddonErrors(s)
end)

test("a Shopping row's total going up asks for a second click", function()
	local s = shopping({ want = { [ROBE] = 3 } })
	s.sim:hover(s:shopRow(14047).Buy)
	s.server:tick(0.4)
	-- Someone takes the cheap ones between the read and the click.
	table.remove(s.server.commodities[14047].tiers, 1)
	s.sim:click(s:shopRow(14047).Buy)
	s.server:tick(0.4)
	eq(s.server:count("ConfirmCommoditiesPurchase"), 0, "not bought")
	eq(s:shopLabel(14047), "2g 88s", "the button asks at the new total")
	ok(s:tooltip():find("More than the row showed (2g 48s)", 1, true), "tooltip: " .. s:tooltip())
	s.sim:click(s:shopRow(14047).Buy)
	s.server:tick(0.4)
	eq(s.server:count("ConfirmCommoditiesPurchase"), 1, "the second click buys")
	noAddonErrors(s)
end)

test("a Shopping purchase over the second-click amount asks first, as does one click turned off", function()
	for name, settings in pairs({
		["over the amount"] = { confirmAbove = 1 * GOLD },
		["one click off"] = { autoConfirm = false },
	}) do
		local s = shopping({ want = { [ROBE] = 3 }, settings = settings })
		s:shopBuy(14047)
		eq(s.server:count("ConfirmCommoditiesPurchase"), 0, name .. ": not on the first click")
		s.sim:click(s:shopRow(14047).Buy)
		s.server:tick(0.4)
		eq(s.server:count("ConfirmCommoditiesPurchase"), 1, name .. ": on the second")
		noAddonErrors(s)
	end
end)

test("fewer for sale than a recipe needs: the click buys them and the rest stays missing", function()
	local s = shopping({ spec = { tracked = { BAG } } })
	eq(s:shopNames(), "Runecloth 0/2, Mooncloth 0/4", "both missing")
	s.sim:hover(s:shopRow(14342).Buy)
	s.server:tick(0.4)
	eq(s:shopLabel(14342), "Buy 3", "all there is")
	ok(s:tooltip():find("Only 3 for sale of the 4 you need.", 1, true), "tooltip: " .. s:tooltip())
	s.sim:click(s:shopRow(14342).Buy)
	s.server:tick(1.5)
	eq(s:shopNames(), "Runecloth 0/2, Mooncloth 3/4", "one still missing, in its place")
	s.sim:leave()
	s.sim:hover(s:shopRow(14342).Buy)
	s.server:tick(0.4)
	eq(plain(s:shopRow(14342).Cost:GetText()), "None listed", "and none left to buy")
	noAddonErrors(s)
end)

test("a single item a recipe needs is found under its item level and bought one per click", function()
	local s = shopping({ spec = { tracked = { ROD } } })
	eq(s:shopNames(), "Golden Rod 0/2", "needed")
	s.sim:hover(s:shopRow(7001).Buy)
	s.server:tick(0.4)
	eq(s.server:last("SendSearchQuery").args[1].itemLevel, 20, "searched under its item level")
	eq(s:shopLabel(7001), "Buy (2)", "two, one per click")
	eq(plain(s:shopRow(7001).Cost:GetText()), "3g", "for both")
	s.sim:click(s:shopRow(7001).Buy)
	s.server:tick(1.5)
	eq(s:shopNames(), "Golden Rod 1/2", "one in the mail")
	s.sim:click(s:shopRow(7001).Buy)
	s.server:tick(1.5)
	eq(s:shopNames(), "Golden Rod 2/2", "both")
	eq(s.server.money, 97 * GOLD, "the cheapest first")
	noAddonErrors(s)
end)

test("a search takes the Shopping list's place, and its button brings it back", function()
	local s = shopping()
	ok(s:shopShown(), "shown")
	s:search()
	ok(not s:shopShown(), "a search shows its results")
	eq(s:list():GetAlpha(), 1, "in Blizzard's list")
	local toggle = s.G.GoingOnceShoppingToggle
	ok(toggle:IsVisible(), "the button is there")
	eq(toggle:GetText(), "Shopping list (1)", "with how many reagents are missing")
	s.sim:click(s.G.AuctionHouseFrame.SellTab)
	s.server:tick(0.2)
	s.sim:click(s.G.AuctionHouseFrame.BuyTab)
	s.server:tick(0.2)
	ok(not s:shopShown(), "it does not push itself in again")
	s.sim:click(toggle)
	s.server:tick(0.2)
	ok(s:shopShown(), "a click shows it")
	s.sim:click(toggle)
	s.server:tick(0.2)
	ok(not s:shopShown(), "and another hides it")
	-- The Buy column still works under where it was.
	s:click(14047)
	s:click(14047)
	ok(s.server:count("StartCommoditiesPurchase") >= 1, "the Buy column still buys")
	s:closeHouse()
	s:openHouse("Horde")
	s.server:tick(0.2)
	ok(s:shopShown(), "the next visit offers it again")
	noAddonErrors(s)
end)

test("the scan on open leaves the Shopping list up and fills in its prices", function()
	local s = shopping({ settings = { scanOnOpen = true } })
	eq(plain(s:shopRow(14047).Cost:GetText()), "No price yet", "never seen")
	s.server:tick(3)
	eq(s.server:count("SendBrowseQuery"), 1, "the scan ran")
	ok(s:shopShown(), "the list stayed")
	eq(plain(s:shopRow(14047).Cost:GetText()), "80s", "about, from the cheapest")
	eq(plain(s.G.GoingOnceShoppingList.Total:GetText()), "Total: about 80s", "in all")
	noAddonErrors(s)
end)

test("Blizzard's own favorites search as the auction house opens leaves the Shopping list up", function()
	local s = shopping({ spec = { favorites = { 2001 }, hasFavorites = true } })
	s.server:tick(0.3)
	eq(s.server:count("SearchForFavorites"), 1, "Blizzard searched")
	ok(s:shopShown(), "still shown")
	s.sim.run(function()
		s.G.AuctionHouseFrame.SearchBar:StartFavoritesSearch()
	end)
	s.server:tick(0.3)
	ok(not s:shopShown(), "the player's own favorites search takes its place")
	noAddonErrors(s)
end)

test("rows keep their place while the Shopping list shows; it starts over the next time", function()
	local s = shopping({ spec = { tracked = { ROBE, BAG } } })
	s:shopBuy(14047)
	s.server:tick(1)
	eq(s:shopNames(), "Runecloth 10/10, Mooncloth 0/4", "the finished row stays, so the next click cannot miss")
	s.sim:click(s.G.GoingOnceShoppingToggle)
	s.sim:click(s.G.GoingOnceShoppingToggle)
	s.server:tick(0.2)
	eq(s:shopNames(), "Mooncloth 0/4", "gone once it is opened again")
	noAddonErrors(s)
end)

test("the Want box shows beside Track Recipe while the recipe is tracked, and counts down as you craft", function()
	local s = shopping({ spec = { tracked = {} } })
	ok(not s:shopShown(), "nothing tracked, nothing shown")
	s.sim:openProfessions(197)
	local form = s.G.ProfessionsFrame.CraftingPage.SchematicForm
	local box = s.G.GoingOnceWantBox
	ok(box, "made with the Professions window")
	ok(not box:IsShown(), "hidden while the recipe is not tracked")
	local recipeID = form:GetRecipeInfo().recipeID
	s.sim:click(form.TrackRecipeCheckbox)
	s.server:tick(0.1)
	ok(s.G.C_TradeSkillUI.IsRecipeTracked(recipeID, false), "tracked by Blizzard's own checkbox")
	ok(box:IsShown(), "shown once tracked")
	eq(box:GetValue(), 1, "for one craft")
	ok(s.sim:overlap(box, form.TrackRecipeCheckbox) == 0, "clear of the checkbox")
	s.sim.run(function()
		box.IncrementButton:GetScript("OnMouseDown")(box.IncrementButton)
		box.IncrementButton:GetScript("OnMouseUp")(box.IncrementButton)
	end)
	s.server:tick(0.1)
	eq(s:charDB().want[recipeID], box:GetValue(), "kept for the character")
	ok(box:GetValue() >= 2, "more crafts")
	local before = box:GetValue()
	s:fireCast(recipeID)
	eq(box:GetValue(), before - 1, "a craft made counts down")
	for _ = 1, before + 1 do
		s:fireCast(recipeID)
	end
	eq(box:GetValue(), 0, "to none, and no further")
	eq(next(s.G.GoingOnceAPI.GetWanted()), nil, "then nothing is needed")
	s.sim:click(form.TrackRecipeCheckbox)
	s.sim:click(form.TrackRecipeCheckbox)
	s.server:tick(0.1)
	eq(box:GetValue(), 1, "tracking it anew starts at one")
	s.sim.run(function()
		s.G.Settings.GetSetting("GoingOnce_shoppingList"):SetValue(false)
	end)
	s.server:tick(0.1)
	ok(not box:IsShown(), "gone with the setting off, though the recipe is still tracked")
	noAddonErrors(s)
end)

test("the bank counts, also before its first visit after a login", function()
	local s = shopping({ spec = { bank = { { itemID = 14047, count = 3 } } } })
	eq(s:shopNames(), "Runecloth 3/8", "counted by the client")
	s = shopping({
		spec = { bank = { { itemID = 14047, count = 3 } }, bankUncounted = true },
		char = { bank = { [14047] = 5 } },
	})
	eq(s:shopNames(), "Runecloth 5/8", "what it held when last open, while the client does not count it")
	s.server:openBank()
	eq(s:shopNames(), "Runecloth 3/8", "what it holds now")
	eq(s:charDB().bank[14047], 3, "and that is remembered")
	noAddonErrors(s)
end)

test("mail counts until it is taken out, then the bags count it", function()
	local s = shopping({ want = { [ROBE] = 3 } })
	s:shopBuy(14047)
	s.server:tick(1)
	eq(s.G.GoingOnceAPI.GetWanted()[14047], nil, "all bought")
	s.server:openMail()
	eq(s:charDB().mail[14047].count, 24, "seen in the mailbox")
	s.server:openMail(true)
	eq(s:charDB().mail[14047], nil, "taken out")
	eq(s.G.GoingOnceAPI.GetWanted()[14047], nil, "and still counted, in the bags")
	-- A full mailbox shows only part of its mail, so what it does not show may still be there.
	s = shopping({
		char = { mail = { [14047] = { count = 4, at = os.time() - 86400 } } },
		spec = { mail = { { itemID = 2001, count = 1 }, { itemID = 14047, count = 4 } }, mailShown = 1 },
	})
	s.server:openMail()
	ok(s:charDB().mail[14047], "kept while the mailbox hides some")
	noAddonErrors(s)
end)

test("turning the Shopping list on and off works at once", function()
	local s = shopping({ settings = { shoppingList = false } })
	local setting = s.G.Settings.GetSetting("GoingOnce_shoppingList")
	eq(s.G.GoingOnceShoppingToggle, nil, "off")
	s.sim.run(function()
		setting:SetValue(true)
	end)
	s.server:tick(0.2)
	ok(s:shopShown(), "on")
	s.sim.run(function()
		setting:SetValue(false)
	end)
	s.server:tick(0.2)
	ok(not s:shopShown() and not s.G.GoingOnceShoppingToggle:IsVisible(), "off again")
	eq(s:list():GetAlpha(), 1, "Blizzard's list is back")
	eq(next(s.G.GoingOnceAPI.GetWanted()), nil, "nothing wanted")
	noAddonErrors(s)
end)

test("a reagent you track the recipe of is made, not bought: its own reagents are listed", function()
	local BOLT, COAT = 18400, 18404
	local spec = {
		known = deepcopy(SHOP.known),
		recipes = {
			{ id = COAT, name = "Test Coat", makes = 90001, reagents = { { 14048, 6 } } },
			{ id = BOLT, name = "Bolt of Runecloth", makes = 14048, reagents = { { 14047, 5 } } },
		},
		tracked = { COAT },
		bags = { { itemID = 14048, count = 1 } },
	}
	spec.known[#spec.known + 1] = { itemID = 14048, name = "Bolt of Runecloth" }
	local s = shopping({ spec = spec, want = { [COAT] = 2 } })
	eq(s:shopNames(), "Bolt of Runecloth 1/12", "bolts to buy, as nothing says you make them")
	s.sim.run(function()
		s.G.C_TradeSkillUI.SetRecipeTracked(BOLT, true, false)
	end)
	s.server:tick(0.1)
	eq(s:charDB().want[BOLT], 11, "tracking the bolt starts at as many as are missing")
	local wanted = s.G.GoingOnceAPI.GetWanted()
	eq(wanted[14048], nil, "no bolts to buy")
	eq(wanted[14047], 55, "but their cloth")
	s:closeHouse()
	s:openHouse("Horde")
	s.server:tick(0.2)
	eq(s:shopNames(), "Runecloth 0/55", "and that is what the list shows")
	noAddonErrors(s)
end)

test("GetWanted gives other addons every missing reagent, a vendor's too", function()
	local s = shopping({ want = { [ROBE] = 2 }, spec = { bags = { { itemID = 14341, count = 1 } } } })
	local wanted = s.G.GoingOnceAPI.GetWanted()
	eq(wanted[14341], 3, "thread, after the one in the bags")
	eq(wanted[14047], 16, "cloth")
	eq(wanted[12938], 2, "a soulbound reagent")
	noAddonErrors(s)
end)

-- A session with the craft cost on: what it whispers and puts in chat is kept in `sent` and `drafted`.
local function costing(opts)
	opts = opts or {}
	opts.settings = opts.settings or {}
	if opts.settings.craftCost == nil then
		opts.settings.craftCost = true
	end
	local s = shopping(opts)
	s.sent, s.drafted = {}, {}
	s.sim.impl["C_ChatInfo.SendChatMessage"] = function(text, kind, _, target)
		s.sent[#s.sent + 1] = { text = text, kind = kind, target = target }
	end
	-- The sim does not boot Blizzard's chat.
	s.G.ChatFrameUtil = {
		OpenChat = function(text)
			s.drafted[#s.drafted + 1] = text
		end,
	}
	s.server:tick(3)
	return s
end

-- Right-clicks the recipe in Blizzard's own objective tracker and returns its menu's entries: their text, and `pick`,
-- which clicks one. The sim opens no menu frame, so the menu is described and its entries read from that.
function Session:recipeMenu(recipeID)
	local G = self.G
	local module = G.ProfessionsRecipeTracker
	local block, elements
	self.sim.run(function()
		module:BeginLayout()
		module.availableHeight = 600
		module:AddRecipe(recipeID, false)
		block = module:GetExistingBlock(recipeID)
	end)
	self.sim:hover(block.HeaderButton)
	local create = G.MenuUtil.CreateContextMenu
	G.MenuUtil.CreateContextMenu = function(owner, generator)
		local description = G.MenuUtil.CreateRootMenuDescription(G.MenuVariants.GetDefaultContextMenuMixin())
		G.Menu.PopulateDescription(generator, owner, description)
		elements = {}
		for _, element in description:EnumerateElementDescriptions() do
			elements[#elements + 1] = element
		end
	end
	self.sim.run(function()
		block:OnHeaderClick("RightButton")
	end)
	G.MenuUtil.CreateContextMenu = create
	self.sim:takeErrors() -- the quest log's, from the tracker coming up
	local entries = {}
	for _, element in ipairs(elements) do
		local text = G.MenuUtil.GetElementText(element)
		if text then
			entries[#entries + 1] = plain(text)
		end
	end
	entries.pick = function(text)
		for _, element in ipairs(elements) do
			if (G.MenuUtil.GetElementText(element) or ""):find(text, 1, true) then
				return self.sim:input(function()
					element:Pick(G.MenuInputContext.MouseButton, "LeftButton")
				end)
			end
		end
		error("no menu entry with " .. text, 2)
	end
	return entries
end

test("the tracker's menu offers a recipe's cost to the last whisperer, and for your chat box", function()
	local s = costing({ want = { [ROBE] = 2 }, settings = { scanOnOpen = true } })
	s.server:fire("CHAT_MSG_WHISPER", "how much for two robes?", "Ada Quickstitch")
	local entries = s:recipeMenu(ROBE)
	-- 16 Runecloth at 10s, 4 Rune Thread at a vendor's 50s; no one sells Blood of Heroes.
	eq(
		table.concat(entries, " / "),
		"Untrack / Whisper the cost to Ada Quickstitch (3g 60s, 1 with no price)"
			.. " / Put the cost in chat (3g 60s, 1 with no price)",
		"Blizzard's menu, with two entries more"
	)
	entries.pick("Whisper the cost")
	eq(s.sent[1].kind .. " " .. s.sent[1].target, "WHISPER Ada Quickstitch", "sent on the click")
	eq(
		plain(s.sent[1].text),
		"[Test Robe] x2: mats about 3g 60s (16 Runecloth, 4 Rune Thread) plus 2 Blood of Heroes",
		"what it says"
	)
	entries.pick("Put the cost")
	eq(s.drafted[1], s.sent[1].text, "the same line, to edit first")
	s.sim.world.units.target = { name = "Bo Threadneedle", isPlayer = true, friendly = true }
	eq(#s:recipeMenu(ROBE), 4, "a friendly player you target is offered as well")
	s:recipeMenu(ROBE).pick("Bo Threadneedle")
	eq(s.sent[2].target, "Bo Threadneedle", "and gets it")
	s.sim.world.units.target = { name = "Ada Quickstitch", isPlayer = true, friendly = true }
	eq(#s:recipeMenu(ROBE), 3, "once, when the target is who whispered")
	noAddonErrors(s)
end)

test("the craft cost works without the Shopping list, for one craft, and is not there when off", function()
	local s = costing({ settings = { shoppingList = false, scanOnOpen = true } })
	eq(s.G.GoingOnceShoppingToggle, nil, "no Shopping list")
	eq(table.concat(s:recipeMenu(BAG), " / "), "Untrack / Put the cost in chat (3g 80s)", "no one to whisper")
	s = costing({ settings = { craftCost = false } })
	s.server:fire("CHAT_MSG_WHISPER", "?", "Ada Quickstitch")
	eq(table.concat(s:recipeMenu(BAG), " / "), "Untrack", "off: Blizzard's menu as it is")
	noAddonErrors(s)
end)

test("a cost with old or no prices says so in the menu", function()
	local s = costing()
	eq(s:recipeMenu(ROD)[2], "Put the cost in chat (no prices yet)", "nothing scanned")
	s = costing({ settings = { scanOnOpen = true } })
	local now = s.G.GetServerTime()
	s.sim.impl.GetServerTime = function()
		return now + 3 * 86400
	end
	eq(s:recipeMenu(BAG)[2], "Put the cost in chat (3g 80s, prices from 3 days ago)", "scanned three days ago")
	noAddonErrors(s)
end)

test("a cost message fits one chat line however many reagents a recipe has", function()
	local reagents, known, listed = {}, deepcopy(SHOP.known), {}
	for i = 1, 24 do
		reagents[i] = { 80000 + i, 10 }
		local item = { itemID = 80000 + i, name = "Extraordinary Test Reagent " .. i }
		if i % 2 == 0 then
			item.tiers = { { unitPrice = 100, quantity = 50 } }
			listed[#listed + 1] = item
		else
			known[#known + 1] = item
		end
	end
	local s = costing({
		settings = { scanOnOpen = true },
		spec = {
			recipes = { { id = 1, name = "Test Everything", makes = 90001, reagents = reagents } },
			known = known,
			commodities = listed,
			tracked = { 1 },
		},
	})
	s:recipeMenu(1).pick("Put the cost")
	local text = s.drafted[1]
	ok(#text <= 255, "within a chat line: " .. #text)
	ok(text:find("%+%d+ more%) plus .*%+%d+ more$"), "says how many it left out: " .. text)
	noAddonErrors(s)
end)

test("a reagent the game has no details of yet waits, then gets its price and button", function()
	local s = shopping({ spec = { tracked = {} } })
	local infoOf = s.sim.impl["C_AuctionHouse.GetItemKeyInfo"]
	s.sim.impl["C_AuctionHouse.GetItemKeyInfo"] = function(itemKey)
		return itemKey.itemID ~= 14047 and infoOf(itemKey) or nil
	end
	s.sim.run(function()
		s.G.C_TradeSkillUI.SetRecipeTracked(ROBE, true, false)
	end)
	ok(not s:shopShown(), "tracked with the auction house open: only the button comes up")
	s.sim:click(s.G.GoingOnceShoppingToggle)
	s.server:tick(0.2)
	ok(not s:shopRow(14047).Buy:IsEnabled(), "waiting")
	s.sim.impl["C_AuctionHouse.GetItemKeyInfo"] = infoOf
	s.server:fire("ITEM_KEY_ITEM_INFO_RECEIVED", 14047)
	s.server:tick(0.2)
	eq(s:shopLabel(14047), "Buy 8", "ready")
	s:shopBuy(14047)
	eq(s.server:count("ConfirmCommoditiesPurchase"), 1, "and it buys")
	noAddonErrors(s)
end)

test("the Shopping list's pieces keep clear of each other and of Blizzard's", function()
	local s = shopping({ spec = { tracked = { ROBE, BAG } } })
	local view, toggle = s.G.GoingOnceShoppingList, s.G.GoingOnceShoppingToggle
	s.sim:expectNoOverlap(toggle, s.G.GoingOnceScanStatus)
	s.sim:expectNoOverlap(toggle, s.G.AuctionHouseFrame.MoneyFrameBorder)
	s.sim:expectOnScreen(toggle)
	local x, y, w, h = s.sim:rect(view)
	local lx, ly, lw, lh = s.sim:rect(s:list())
	eq(table.concat({ x, y, w, h }, " "), table.concat({ lx, ly, lw, lh }, " "), "over all of Blizzard's list")
	local row = s:shopRow(14047)
	for _, pair in ipairs({ { "Name", "Have" }, { "Have", "Each" }, { "Each", "Cost" }, { "Cost", "Buy" } }) do
		eq(s.sim:overlap(row[pair[1]], row[pair[2]]), 0, pair[1] .. " and " .. pair[2])
	end
	eq(s.sim:overlap(view.ScrollBox, view.Total), 0, "the total is under the rows")
	eq(s.sim:overlap(view.Total, view.Elsewhere), 0, "and over the vendor line")
	noAddonErrors(s)
end)

-----------------------------------------------------------------------------------------------------------

local filter = arg and arg[1]
-- tests/run.sh shares the scenarios out over processes: GOINGONCE_SHARD=2/8 runs the second of every eight.
local shard, shards = (os.getenv("GOINGONCE_SHARD") or "1/1"):match("^(%d+)/(%d+)$")
shard, shards = tonumber(shard), tonumber(shards)
local passed, failed = 0, 0
for i, t in ipairs(tests) do
	if (i - shard) % shards == 0 and (not filter or t.name:find(filter, 1, true)) then
		local ok_, err = xpcall(t.fn, debug.traceback)
		if ok_ then
			passed = passed + 1
			print("ok    " .. t.name)
		else
			failed = failed + 1
			print("FAIL  " .. t.name .. "\n      " .. tostring(err):gsub("\n", "\n      "))
		end
	end
end
print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
