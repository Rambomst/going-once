-- Going Once: auction prices on item tooltips, for your faction's auction house and the neutral one, through
-- TooltipDataProcessor, which reaches every item tooltip (bags, chat links, other addons' frames) without touching
-- Blizzard's tooltip code. Holding Shift over a stack prices the whole stack.
local _, ns = ...

local LABEL = NORMAL_FONT_COLOR
local DIM = GRAY_FONT_COLOR

local function Readable(value)
	if issecretvalue and issecretvalue(value) then
		return nil
	end
	return value
end

local function ShortAge(seconds)
	if seconds < 3600 then
		return string.format("%dm", math.max(1, math.floor(seconds / 60)))
	elseif seconds < 86400 then
		return string.format("%dh", math.floor(seconds / 3600))
	end
	return string.format("%dd", math.floor(seconds / 86400))
end

local function Percent(change)
	local rounded = math.floor(change * 100 + 0.5)
	return (rounded > 0 and "+" or "") .. rounded .. "%"
end

-- The stack the tooltip shows, when Shift is held over one in your bags.
local function StackCount(data)
	if not IsShiftKeyDown() then
		return 1
	end
	local guid = Readable(data.guid)
	local location = guid and C_Item.GetItemLocation(guid)
	if location and location:IsValid() then
		return C_Item.GetStackCount(location) or 1
	end
	return 1
end

local function AddPrices(tooltip, data)
	if not ns.db or not ns.db.tooltipPrices or not data or tooltip:IsForbidden() then
		return
	end
	local itemID = Readable(data.id)
	if type(itemID) ~= "number" then
		return
	end
	local own = ns.PlayerHouse()
	local houses = own == "Neutral" and { own } or { own, "Neutral" }
	local count, now = nil, GetServerTime()
	for _, house in ipairs(houses) do
		local price, seen, listed = ns.LatestPrice(itemID, house)
		if price then
			count = count or StackCount(data)
			local label = LABEL:WrapTextInColorCode(house .. " AH")
			if count > 1 then
				label = label .. LABEL:WrapTextInColorCode(" x" .. count)
			end
			label = label .. " " .. DIM:WrapTextInColorCode(ShortAge(now - seen) .. ", " .. listed .. " listed")
			tooltip:AddDoubleLine(label, ns.Money(price * count), 1, 1, 1, 1, 1, 1)
			local change, listedNow, listedAverage, days = ns.Trend(itemID, house)
			if change then
				tooltip:AddDoubleLine(
					DIM:WrapTextInColorCode("   " .. days .. " days"),
					DIM:WrapTextInColorCode(
						string.format(
							"%s, %d listed (avg %d)",
							Percent(change),
							listedNow,
							math.floor(listedAverage + 0.5)
						)
					),
					1,
					1,
					1,
					1,
					1,
					1
				)
			end
		end
	end
end

if TooltipDataProcessor and Enum.TooltipDataType then
	TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, AddPrices)
end
