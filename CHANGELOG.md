# Changelog

## v1.7.0

Two extras for crafters, both off until you turn them on in the settings (`/goingonce`). Left off, nothing changes.

- **Shopping list for tracked recipes.** Tick Blizzard's Track Recipe box in the Professions window and say how many
  to make in the Want box beside it. The Buy tab then opens with the reagents you still need, after your bags, bank
  and mail, each with a Buy button for the missing amount and what it costs. Any search you make takes its place, and
  a button under the list brings it back.
  - What vendors sell is named under the list instead of bought here at a markup.
  - Track the recipe for a reagent you make yourself (a bolt of cloth) and the list buys its cloth instead.
  - The Want box counts down as you craft.
- **Craft cost in the tracker's menu.** Right-click a tracked recipe in the objective tracker to whisper what its
  reagents cost to whoever whispered you last or to your target, or to put the line in your chat box.
- `GoingOnceAPI.GetWanted()` tells other addons what your tracked recipes still need. Bulk Goods 1.1.0 uses it at
  vendors.

## v1.6.0

- **Sort by Available.** Click the column heading to see the most units listed first. Click again for the fewest.
  New pages join the sorted list as they load. The heading uses the auction house's hover and sort arrow.
- **Widen Sell from your bags.** Drag the handle on the right edge or the bottom-right grip to show more of each item
  name. Going Once remembers the width. The rows highlight on hover, including over Post, and the scrollbar lines up
  with the one on the Sell tab.
- **A Post list row's tooltip shows the price its read finds.** It could keep the old price while the row showed the
  new one.

## v1.5.0

- **Post several at once, as you buy them.** Right-click Post to choose how many, and the button shows it:
  `Post (5)`. Ctrl-click Post to post every one you carry. A click still posts one copy of an item, or every trade
  good you carry. Copies of an item go up as an auction each, and the button counts them: `3/10`. If the auction
  house stops partway, chat says how many went up, even with chat lines off.
- **Shift-click Post** posts at the other price when a few cheap listings sit under a jump. A right-click did too
  before; it now chooses the amount.
- **The Post list no longer jumps around while you sell.** It used to sort again after every post, by the prices
  you had read since, so rows moved under the mouse. Now it keeps the order it opened with until you next open the
  Sell tab.

## v1.4.1

- **Click the scan's line to pause it**, and click again to let it go on from where it stopped. While it scans, the
  line says so.
- **The scan pauses while the Sell tab is open**, so it no longer gets in the way of posting. It goes on when you
  leave the Sell tab, or right away if you click its line.
- A scan stopped by a search of your own now says "Click to scan again", since a click starts it over.

## v1.4.0

- **Post looks past a few cheap listings.** When a few (a quarter of all listed at most) sit under a jump in price
  of a quarter or more, Post uses the price above the jump, since the next buyer takes those few anyway: 3 listed
  at 70s under 40 at 1g 50s post at 1g 50s. The tooltips say what it skipped, and a right-click or Shift-click on
  Post posts at the cheapest instead.
- **A setting for it:** "Post above a few cheap listings" (on). Off, Post uses the cheapest, the row's price turns
  orange, the tooltips warn that it may sell for more, and the right-click posts above the jump.
- **Buy several of one gear item.** Right-click or Shift-click its Buy button to choose how many, as for trade
  goods. Blizzard takes gear one purchase per click, so each click buys the next cheapest and the button counts
  down: `Buy (3)`, `Buy (2)`. Its tooltip gives about what the rest cost.
- **Junk stays off the Post list.** The new setting "Hide junk in the Post list" (on) keeps gray items off it, since
  a vendor buys them.

## v1.3.1

- **The Post list includes your reagent bag.** Gems, cloth, herbs and the other reagents kept there were missing from
  it, and a trade good split between the reagent bag and your other bags showed only part of what you carry.

## v1.3.0

- **Prices.** Opening the auction house scans every item's cheapest price and how many are listed, at most every 15
  minutes for each house. Buying and posting go first while it runs. A line under the list shows how far it is and
  how old the prices are; click it to scan again. Hold Shift as you open the auction house to skip the scan, or turn
  it off in the settings. Your own searches and the rows you rest the mouse on update prices too.
- **Your faction's auction house and the neutral one keep their prices apart.** Booty Bay, Gadgetzan and Everlook
  have their own.
- **Item tooltips** show the price at your faction's house and at the neutral one, with how long ago it was seen and
  how many were listed. Once there are three days of prices, a second line compares it with the usual price. Hold
  Shift over a stack for the whole stack's price.
- **A Post list beside the Sell tab** shows everything in your bags the auction house takes, most valuable first.
  Rest the mouse on an item and click Post: a trade good posts every one you carry at the cheapest price listed,
  anything else one at a time. Below what a vendor pays it asks for a second click. Its tooltips list the cheapest
  listings, with how many of each.
- **Addons that read Auctionator's prices** (SkillUp Forever, DisenchantBuddy, Syndicator and others) get Going
  Once's while Auctionator is not installed. With Auctionator or AHDB installed, Going Once keeps the prices their
  scans find instead of scanning on its own.
- The chat line setting is now "Chat lines": purchases, posts and scans.

## v1.2.1

- The red "Internal auction error" no longer flashes when you buy gear whose price has copper in it. The auction
  house sends it for every such buyout and sells the item anyway, so the message meant nothing. A purchase that
  really fails still says why.

## v1.2.0

- The list no longer stutters when you run the mouse over many rows or scroll with the mouse on it. A row is read
  when the mouse rests on it, not while it passes over, and a read no longer makes the game draw the whole list
  again.
- A row keeps the price the list showed until your next search or purchase. If the cheapest one costs more by the
  time you get to it, the Buy button turns orange and asks for a second click, as before.
- A read that was still waiting its turn is dropped when the mouse leaves its row, so fewer searches count against
  the auction house's limit.

## v1.1.1

- Now also on [Wago Addons](https://addons.wago.io/addons/going-once). Nothing changes in game.

## v1.1.0

- Shift-click a trade good's Buy button to choose how many to buy, as at a vendor; right-click still works. The
  tooltip says so near the top, and the first time you buy a single trade good a chat line says how to buy more.
- The settings page lines its options up, and the chat option is now called "Chat line after buying".

## v1.0.0

First release.

- A Buy column at the right of the auction house browse list, with a button for every row. Hovering a row reads its
  auctions; one click buys the cheapest gear at its buyout price, or a trade good at the listed price.
- Gear asks for a second click when it costs more than the list shows, or at least the amount set in Options,
  AddOns, Going Once (any amount in gold, silver and copper; 50 gold to start with, 0 for never).
- Trade goods buy as many as you set with a right-click, remembered for each item. A price above the list shows
  the total and waits for a second click.
- A chat line after each purchase with the item and what you paid. When the auction house flashes "Internal auction
  error" for a purchase that goes through anyway, the line says so.
- A log of the last 200 auction house steps in the saved variables, for bug reports.
