# CurseForge project page

Paste these into the project settings. The repository is the source of truth; edit here first.

The description below includes the v1.6.0 changes. The last confirmed store edit was for v1.5.0 on 2026-12-10.
CurseForge's description editor is a Markdown source box that keeps each paragraph and list item on one line: clear it
and type the section below with its lines unwrapped, rather than pasting the wrapped text over it.

## Summary

Buy and post in one click, with auction prices in tooltips for your faction's house and the neutral one.

## Description

Buying from the auction house takes a click on the item, a wait for its auctions, a pick, then Buyout and a
confirmation. **Going Once** adds a **Buy** column to Blizzard's browse list instead, with a button for every row:

- **Gear:** hover the row, click Buy, and the cheapest is yours at its buyout price. Gear at or above an amount you
  choose, and gear that now costs more than the list shows, asks for a second click first. To buy several,
  right-click or Shift-click the button for how many: each click buys the next one and the button counts down.
- **Trade goods:** one click buys at the listed price. Right-click or Shift-click the button to choose how many to
  buy, remembered for each item. If the price went up, the button shows the total and waits for your second click.
- **The tooltip** says what a click will do, and **a chat line** says what each purchase cost.
- **Sort by Available** to see the items with the most units listed first. Click again for the fewest.

It also keeps the prices it sees:

- **A scan when the auction house opens** reads every item's cheapest price and how many are listed, at most every
  15 minutes. Buying and posting go first while it runs. Hold Shift as you open it to skip.
- **Your faction's auction house and the neutral one** (Booty Bay, Gadgetzan, Everlook) keep their prices apart.
- **Item tooltips** show both, with how old the price is, how many are listed and how it compares with the last days.
- **A Post list beside the Sell tab** shows what in your bags sells, most valuable first: rest the mouse on an item,
  click Post, and it goes up at the cheapest price listed, unless a few sit well under the rest. Right-click Post to
  choose how many, or Ctrl-click to post every one. Its tooltip lists the cheapest listings. Drag the handle on the
  right edge to show longer item names. Going Once remembers the width.
- **Addons that read Auctionator's prices** keep working without Auctionator: SkillUp Forever, DisenchantBuddy,
  Syndicator and others get Going Once's.

Settings are in Options, AddOns, Going Once, or type **/goingonce**: buying trade goods on one click, the amount from
which gear needs a second click (any amount in gold, silver and copper), the scan on open, tooltip prices, the Post
list, posting above a few cheap listings, hiding junk from the Post list and the chat lines.

Every purchase and post still takes a click, as Blizzard requires. Going Once works in Blizzard's own auction house
window, alongside Auctionator or on its own.

---

### Buy me a coffee?

<a href="https://ko-fi.com/ram01"><img src="https://storage.ko-fi.com/cdn/brandasset/v2/support_me_on_kofi_beige.png" alt="Support me on Ko-fi" width="254" height="51"></a>

## Categories

Auction & Economy.

## Donation

General tab, Donation Method: Ko-fi, username `ram01` (set 2026-11-16): a Donate link on the project page. The
description also ends with the Ko-fi badge above, as the Nexus pages do (saved 2026-11-16).

The badge is HTML because only HTML keeps its size: the image is 980 by 198. The editor shows a saved description
back as Markdown and turns the badge into `[![Support me on Ko-fi](...)](https://ko-fi.com/ram01)` without the size,
so before saving any later edit, put the HTML line back in its place, or the badge goes up at full width.

## Avatar

`media/icon-400.png`, rendered from `media/icon.svg` with `rsvg-convert -w 400 -h 400 media/icon.svg -o media/icon-400.png`.

## Screenshots

Upload them in the Media tab (drag the files in), with these titles and descriptions:

- `docs/screenshots/buy-column.png`: **The Buy column.** A Buy button on every row of Blizzard's browse list.
  On the page since 2026-11-16, featured.

Still wanted, without other players' names in view: a trade good set to buy 25 with its tooltip, the chat line
after a purchase, and the settings page.

## Wago Addons

Use the same summary and description on https://addons.wago.io/addons/going-once. They are in its
Settings, General: the description is a Markdown code editor with Write and Preview tabs (type each line, Enter
between lines), saved with Save changes. Wago keeps the badge's HTML as typed.
