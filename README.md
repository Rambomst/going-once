# Going Once

Buy and post in one click at the auction house, with the prices of every house you visit, for World of Warcraft:
Forever.

Buying from Blizzard's auction house means clicking an item, waiting for its auctions, picking one, then Buyout
and a confirmation. Going Once adds a **Buy** column at the right of the browse list: hover a row, click its Buy
button, and the cheapest one is yours. It keeps the prices it sees, for your faction's auction house and the neutral
one apart, shows them on item tooltips, and puts a **Post** list beside the Sell tab.

![The auction house browse list with Going Once's Buy column](docs/screenshots/buy-column.png)

### Buying

- Click **Available** to show the items with the most units listed first. Click again for the fewest.
  The sort covers the loaded search results and includes each new page as it arrives.
- **Gear and other single items:** resting the mouse on a row reads its auctions, and one click buys the cheapest
  at its buyout price. It asks for a second click when the cheapest now costs more than the list shows, or costs
  at least an amount you choose (50 gold to start with).
- **Several of one gear item:** right-click or Shift-click its button to choose how many. Blizzard takes gear one
  purchase per click, so each click buys the next cheapest and the button counts down, `Buy (3)`, `Buy (2)`; its
  tooltip gives about what the rest cost.
- **Trade goods:** the button says `Buy`, or `Buy 20` for a stack. A click asks the auction house for the price.
  If every unit costs what the list shows, that click buys; if they cost more, the button shows the total and
  the next click buys. Right-click or Shift-click the button to choose how many to buy, remembered for each item.
- **The tooltip** says what a click will do. The button is greyed out when you can't afford it, when only your
  own auctions are left, or when the auctions only take bids.
- **A chat line** after each purchase names the item and what you paid. If the auction house refuses a purchase,
  the chat says so.

### Prices

- **A scan when the auction house opens** reads every item's cheapest price and how many are listed, at most every
  15 minutes for each house. The auction house sends its list 500 rows at a time, about two pages a second, so a
  busy house takes half a minute or so. Buying goes first meanwhile: the scan waits for it and then goes on. While
  the Sell tab is open the scan pauses, so posting never waits for it, and it goes on when you leave the tab. The
  line under the list shows how far it is, or how old the prices are: click it to pause the scan or let it go on,
  or to scan again. Hold Shift as you open the auction house to skip the scan.
- **Your searches count too:** every search you make, and every row you rest the mouse on, updates the prices of
  what it shows.
- **Your faction's house and the neutral one are kept apart.** The auction houses of Booty Bay, Gadgetzan and
  Everlook trade across factions and have prices of their own, and each ruleset has its own houses.
- **Item tooltips** show the price at your faction's house and at the neutral one, how long ago it was seen and how
  many were listed. Once there are three days of prices, a second line compares it with the usual price. Hold Shift
  over a stack for the whole stack's price.

### Selling

- **The Post list** beside the Sell tab shows everything in your bags the auction house takes, most valuable first.
  Rest the mouse on an item, then click Post: a trade good posts every one you carry at the cheapest price listed,
  anything else one copy. Drag the handle midway down the right edge or the bottom-right grip to show longer item names.
  Going Once remembers the width.
- **Post several:** right-click Post to choose how many, as for buying, and the button shows it: `Post (5)`. The
  amount stays on that item until you close the auction house. Ctrl-click Post to post every one you carry. Copies
  of an item go up as an auction each, and the button counts them: `3/10`.
- **Rows stay where they are while you sell.** The list sorts by value when the Sell tab opens and keeps that order
  as you post and as prices come in; it sorts again the next time you open the tab.
- **Its tooltips list the cheapest listings** the read found, with how many of each and which are yours: under the
  item's own tooltip, and the Post button's.
- **A few cheap listings don't set the price.** When a few (a quarter of all listed at most) sit under a jump in
  price of a quarter or more, Post uses the price above the jump: the next buyer takes those few anyway. So 3
  listed at 70s under 40 at 1g 50s post at 1g 50s. The tooltips say what it skipped; Shift-click Post to post
  at the cheapest instead. With the setting off, Post uses the cheapest, the row's price turns orange, the tooltips
  warn that it may sell for more, and the Shift-click posts above the jump.
- With none listed, it posts at the last price seen at that house. With no price at all, set your own in the Sell
  tab as before: right-click the item in your bags.
- Below what a vendor pays, it asks for a second click. It posts for as long as the Sell tab's duration says.

### Shopping for tracked recipes (off until you turn it on)

Two extras for crafters. Both are off to start with, and add nothing to the game's windows until you turn them on in
the settings.

- **The shopping list:** tick Blizzard's own **Track Recipe** box in the Professions window and say how many to make in
  the **Want** box beside it. While something is missing, the auction house opens on a list of the reagents you still
  need, with what you have, the price, and a Buy button for the missing amount: rest the mouse on a row, then one click
  buys. A search of your own takes its place, and the button under the list brings it back.
  - It counts your bags, your bank and your mailbox, where purchases go. The Want box counts down as you craft.
  - What vendors sell without limit (thread, vials, spices) is named under the list, not bought here at a markup. With
    [Bulk Goods](https://www.curseforge.com/wow/addons/bulk-goods), a vendor's quantity window opens at the amount
    you need.
  - For a reagent you make yourself, such as a bolt of cloth, track its recipe too: the list then buys what the bolts
    take instead of the bolts.
- **The craft cost:** right-click a tracked recipe in the objective tracker to whisper what its reagents cost to whoever
  whispered you last or to your target, or to put the line in your chat box to edit first. Reagents with no known
  price are named apart from the total.

### Other addons

Addons that read Auctionator's prices (SkillUp Forever, DisenchantBuddy, Syndicator and others) get Going Once's
while Auctionator is not installed: the price at the auction house you are at, else at your faction's. Auctionator's
shopping lists are not part of that, so those addons use their own way to search. With Auctionator installed,
Going Once leaves its API to it. With Auctionator or AHDB installed, Going Once keeps the prices their scans find
instead of scanning on its own.

Every purchase and post needs a click: that is Blizzard's rule. The one thing Going Once does without a click is
accept a trade good's price you clicked for, when it matches the list.

## Install

Install Going Once through CurseForge or Wago, or extract the GitHub release ZIP into
`World of Warcraft/_forever_/Interface/AddOns`.
[CurseForge](https://www.curseforge.com/wow/addons/going-once) · [Wago](https://addons.wago.io/addons/going-once) · [GitHub Releases](https://github.com/Rambomst/going-once/releases/latest)

## Settings

In Options, AddOns, Going Once, or type `/goingonce`:

- **Buy trade goods on one click** (on): when the price matches the list, the first click buys.
- **Second click for gear from** (50 gold): gear at this price or more needs a second click. Type any amount in
  gold, silver and copper; leave it at 0 to never ask. Gear that costs more than the list shows always asks.
- **Scan prices when the auction house opens** (on): with it off, the line under the list scans on a click.
- **Auction prices in item tooltips** (on).
- **Post list beside the Sell tab** (on).
- **Post above a few cheap listings** (on): off, Post uses the cheapest and warns instead.
- **Hide junk in the Post list** (on): gray items stay off it, since a vendor buys them.
- **Chat lines** (on): after each purchase, post and scan.
- **Shopping list for tracked recipes** (off): the Want box and the list on the Buy tab.
- **Craft cost in the tracker's menu** (off): whisper or type what a tracked recipe's reagents cost.
- **Saved trade good amounts:** Forget puts every trade good back to buying one at a time.

## "Internal auction error"

Forever's auction house answers a gear buyout whose price has copper in it (say 35s 98c) with a red "Internal
auction error", and sells the item anyway a few seconds later. Going Once does not show that message for its own
purchases: the Buy button waits for the real answer, and the chat line says what was bought. The game's own Buyout
button sends the same request, so the message may still show there.

If a purchase really fails, the chat says why. If no answer comes at all, it says to check your mail before buying
again.

## Bugs and ideas

Report them as an [issue](https://github.com/Rambomst/going-once/issues). For a purchase, post or scan that went
wrong, type `/reload` after it and attach the `log` part of `WTF/Account/<account>/SavedVariables/GoingOnce.lua`: it
lists the last 200 steps, from what was searched to every answer and error the auction house sent.

## Support

If Going Once saves you some clicks and you'd like to say thanks, you can
[buy me a coffee on Ko-fi](https://ko-fi.com/ram01). It's free either way.

## Development

The addon runs six files, plus the settings row template in `GoingOnce.xml`:

- `GoingOnce.lua`, the Buy column and what it shares:
  - **Offers** (`Send`, `ReadItem`, `ReadCommodity`): reading a row's auctions, and what a read found.
  - **Hover** (`Rest`, `WatchPointer`): a row is read once the mouse rests on it. A sweep down the list, or a list
    still scrolling under the mouse, reads nothing.
  - **Mute** (`Mute`, `Unmute`): Blizzard's list does not hear the refresh a hover read causes.
  - **Purchases** (`BuyItem`, `BuyCommodity`, `Confirm`, `GiveUp`): the one purchase in flight, from the click to
    the auction house's answer.
  - **Slots**: a row's button in the Buy column, its label and tooltip (`Slot:State`).
  - **Settings**: the panel, `GoingOnceMoneyControlMixin` (the gold, silver and copper row) and
    `GoingOnceButtonControlMixin` (the Forget button, lined up with the other controls).
- `Prices.lua`: the prices of each house (`GoingOncePrices`), the scan on open and its status line, and the prices
  for other addons (`GoingOnceAPI`, and Auctionator's price calls when Auctionator is not installed).
- `Tooltip.lua`: the price lines on item tooltips.
- `Sell.lua`: the Post list and the one post in flight, from the click to the auction house's answer.
- `Recipes.lua`: what the tracked recipes still need (`Needs`), the Want box, the bank and mailbox counts, the vendor
  goods and their prices, and the cost in the tracker's menu. It registers events only for the settings that are on.
- `Shopping.lua`: the shopping list over Blizzard's results. Its rows are slots like the Buy column's with a `need`, so
  a click goes through the same purchase.

The auction house rules it is built on:

- A browse row has no auction ID, and the server only takes a bid on an auction from the last item search sent.
  So resting the mouse on a row searches that item, and a click on an older read only reads again.
- `PlaceBid` and `StartCommoditiesPurchase` need a click (a hardware event); `ConfirmCommoditiesPurchase` does
  not, which is how a trade good buys on one click.
- A search sent while a trade good's price quote is open spoils the quote ("Internal auction error"), so no read
  goes out while a purchase is in flight.
- An error from the auction house names no request, and the server answers a buyout whose price has copper in it
  with "Internal auction error" before it sells the item (every such buyout logged in game, and none at a whole
  silver price). So a purchase ends on its own answer (`AUCTION_HOUSE_PURCHASE_COMPLETED`, the "You won an
  auction" notification, or the commodity events), and on an error only when only a bid could have caused it.
  While such a bid is out, Blizzard's frame does not hear errors (`MuteErrors`): the expected one is dropped and
  any other is flashed by the addon.
- Every item search makes the server refresh the browse list, and Blizzard draws the whole list again from the
  top for each refresh: one hover read drew 57 rows in the tests, and a sweep down the list stuttered in game. So
  Blizzard's browse frame is taken off the refresh event while a hover read is answered, with `UnregisterEvent`
  and `RegisterEvent`, which leave Blizzard's Lua alone. The row keeps the price it had until the next search or
  purchase, as it does without Going Once; the button and its tooltip show what the read found. A browse search,
  or anyone else's request, puts the frame back on the event at once. For every refresh the list does hear,
  Going Once puts the scroll position back.
- Search queries are limited to 100 a minute, so a read waits for the mouse to rest (0.15 s on a row, 0.04 s on
  its Buy button, and 0.25 s after the list last scrolled).
- Nothing is written into Blizzard's tables. Blizzard sizes the browse table to the list's scroll box, so Going
  Once makes the scroll box a column narrower and Blizzard lays out the narrower table itself; the Buy column fills
  the space. Rows are followed with `hooksecurefunc` hooks on the list's table builder (`ArrangeCells`,
  `RemoveRow`), so Blizzard's own buying keeps running untainted.
- A scan is an empty browse search paged to the end, as Auctionator's is: one row per item with its cheapest price
  and how many are listed. The server sends 500 rows a page, about two pages a second. Forever's full scan
  (`ReplicateItems`) is faster but not used: it misses part of the trade goods' auctions (8 to 70 percent of an
  item's, AHDB found) and every addon shares one every 15 minutes.
- The player goes first: a scan sends no page while a purchase or post is out, while the amount box is open, or for
  3 seconds after a read (a click to buy what it priced may follow), and picks up from the same page. Reads wait
  only for the scan's first answer, and the scan's search waits until the refresh of the last read has come: either
  could otherwise pass for the other.
- Blizzard's Create Auction button is greyed out whenever `C_AuctionHouse.IsThrottledMessageSystemReady()` says no,
  and a scan asks for a page about twice a second, so a scan sends nothing while the Sell tab is open unless a click
  on its line lets it go on there (until the tab next opens). A paused scan picks up from the same page with
  `RequestMoreBrowseResults`, as long as no other browse search has replaced its results; one that has stops it.
- One row of an item's auctions can hold several at one price (its `quantity`), and its `buyoutAmount` is one
  item's: Blizzard's sell frame prices a post from it per item, and its Buyout button bids exactly that, for one.
- The house comes from the auctioneer as the auction house opens: Alliance or Horde at a faction house, no faction
  at the neutral one. Prices are kept per region, ruleset and house.
- `PostItem` and `PostCommodity` need a click. Before the weekly maintenance the server asks to confirm a post, and
  Blizzard's dialog for that only confirms Blizzard's own sell frame's post, so while one of Going Once's posts is
  out Blizzard's frame does not hear `AUCTION_HOUSE_POST_WARNING` and the Post button asks for a second click.
- Several copies of an item go to one `PostItem` with their count, up to `GetAvailablePostCount`, as Blizzard's sell
  frame does; the server then creates an auction for each, one after another (`AUCTION_MULTISELL_UPDATE`). The post
  counts as done once all are up, by the multisell count, `AUCTION_HOUSE_AUCTION_CREATED` or the copies gone from
  the bags, whichever gets there first, so it does not hang on which events Forever's server sends.
- The shopping list searches one item at a time, as the mouse rests on it. `C_AuctionHouse.SearchForItemKeys` would
  fill Blizzard's list with all of them at once, but Forever's server was seen not to answer it, and a request it never
  answers blocks the auction house until you log out.
- An item is listed under a key with its item level. A trade good is found by its ID alone; any other single item only
  under its level.

### Prices for other addons

`GoingOnceAPI.GetPrice(item, house)` takes an itemID or link, and `"Alliance"`, `"Horde"`, `"Neutral"` or nil (the
open auction house, else the player's faction's). It returns the cheapest unit price seen in copper, when it was seen
(server time) and how many were listed, or nil. `GoingOnceAPI.GetHouse()` names the house nil stands for, and
`GoingOnceAPI.RegisterCallback(callback)` calls `callback()` after prices change.

`GoingOnceAPI.GetWanted()` returns how many of each reagent the player's tracked recipes still need, as
`{ [itemID] = count }`, after their bags, bank and mailbox. It is empty while the shopping list is off.

Lua is formatted with [StyLua](https://github.com/JohnnyMorganz/StyLua): run `stylua .`, which reads `.stylua.toml`.

### Tests

The tests run the addon on forever_sim, the headless Forever client from
[forever-core](https://github.com/cjber/forever-core), with Blizzard's real auction house and settings code and a
stand-in for the auction house server (`tests/fake_ah.lua`). They need LuaJIT, Python 3 and git:

```bash
tests/run.sh
```

The first run downloads forever_sim at the commit pinned in `tests/forever_sim.txt`, and the Blizzard UI source and
client data it runs against, into `~/.cache/goingonce-sim`.

- `tests/run.sh "trade good"` runs only the scenarios whose names contain that text.
- The scenarios run side by side, in one process per CPU up to 12. `GOINGONCE_JOBS=1` runs them one at a time.
- `FOREVER_SIM` points the tests at another forever_sim folder, such as the one in a forever-core checkout
  (`.agents/skills/wow-forever-addon/tooling/forever_sim`).
- `GOINGONCE_BASELINE=1` runs a scenario on Blizzard's UI alone, to tell a gap in the sim from a fault in the
  addon. `GOINGONCE_ADDON_DIR` runs the scenarios against another copy of the addon, such as an installed one.

CI runs the tests on every push and pull request.

### Releasing

Update the changelog, then push when ready. GitHub Actions tests and prepares the addon ZIP and release notes.
Review the artifact and explicitly approve GitHub publication. [Release guide](docs/releasing.md)

### In game

Copy or link this repository into `Interface/AddOns` as `GoingOnce` (the folder name has to match the TOC's), then
restart the game, which only looks for new addon folders at startup. After that, `/reload` loads your changes.

## License

MIT
