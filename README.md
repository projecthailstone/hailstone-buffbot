# Buffbot for Hailstone

A buff bot for the [Hailstone](https://github.com/projecthailstone) EverQuest client. Park a caster somewhere, press
Start, and players come to it: they send a tell, get a list of what it offers, and pick the spells they want on
themselves or their pet. It runs as a Lua script with one window that shows the queue, the cast going on and how
many tells it has left this minute.

## What players do

Players talk to the bot by tell:

| They send | The bot |
|---|---|
| `buffs` (or `list`, `help`, or anything it doesn't understand) | sends the menu: `Buffs: 1 Virtue, 2 Temperance, 3 SoW. Pet: 1 3. Tell me: buff 1 2, pet 1, buff all.` |
| `more` | sends the next page, when the menu needs more than one tell |
| `buff 1 3`, `buff 1-3`, `buff all` | queues those spells on them |
| `buff virtue`, `buff sow`, `buff spirit of wolf` | the same, by a short name you set, by initials, or by name |
| `pet 1`, `pet all` | queues spells on their pet |
| `buff 1 force` | casts it again, even if the bot cast it on them a short while ago |
| `cancel` | takes their casts off the queue |
| `where` | sends the bot's zone and location |
| `queue` | sends how many casts are ahead of them, and about how long they'll wait |

When the buffs land, the bot sends nothing more. If a spell didn't land, the player gets one line at the end, for
example `Couldn't cast: Temperance (would not stack).`

If the player is out of range, or in another zone, the bot sends one tell with where it is
(`You're too far away. I'm in The Plane of Knowledge at loc 123, -57.`) and holds their casts for two minutes
(Access > Hold for players away) while they walk over.

## The chat limit

Stock EQEmu lets a player send only **4 tells a minute** (`Chat:MinimumMessagesPerInterval`, plus karma up to
`Chat:MaximumMessagesPerInterval` = 12). Every tell past that is refused with *"You have been rate limited..."*, and
**more than 20 in a minute disconnects you** (`Chat:MaxMessagesBeforeKick`). Shouts, auctions and OOC count toward
the same limit. Buffbot is built around this:

- Every tell it sends waits in one queue. In any 60 seconds it never sends more than the budget (4 by default,
  Settings > Tells a minute), with at least 1.5 s between two tells.
- The tells, shouts, auctions and OOC messages you send yourself count against the budget too.
- If the server still refuses one, Buffbot waits the seconds the server gave and lowers its budget by one. The window
  shows it, and **Reset** puts it back.
- Each request gets one answer. Two answers for the same player are merged into one tell, and an answer that has
  waited more than two minutes is dropped instead of sent late.
- A player gets at most 4 answers in 5 minutes. A tell that looks like another bot's answer gets none, so two bots
  can't loop.
- A player asking for something new waits a minute between requests (Access > Wait between requests). The menu is
  always free.

## The window

The top of the window has Start / Pause, your mana, the tells used this minute (one pip per tell, turning amber, then
red), and what the bot is doing: the spell and its target with a cast bar, a memorize, or waiting.

| Page | |
|---|---|
| **Queue** | who is waiting for what, guild members marked, why a cast waits (out of range, mana, the gem), and a cross to take one off |
| **Spells** | the menu as players see it, then every spell you have: tick to offer it, its menu number, a short name players can use (`sow`), whether pets can have it, and arrows to change its place in the menu |
| **Access** | who may ask (everyone, your guild, your group or a friends list), guild first, the wait between requests, a list of names to never buff, the queue's limits and how long to hold casts for players who walked away |
| **Settings** | tells a minute, retries after a fizzle, memorizing into a spare gem, sitting for mana, telling far players where you are |
| **Log** | what was asked for, cast and refused |

## How it casts

- **Guild first:** members of your guild go ahead of everyone else (Access > Guild first). Within that, players take
  turns, so one `buff all` doesn't hold up the line. A player's own spells go in the order they asked.
- Before each cast it checks that the target is in the zone and in range, that you have the mana and that the gem is
  ready. A cast that has to wait doesn't block the next player's.
- It targets, casts and reads the result in chat. After a fizzle or an interruption it tries again (twice by
  default). "Did not take hold", "would not have taken hold" and "too powerful for your target" end that cast.
- **Rebuff memory:** a server sends a target's buffs only to some players (GMs, the Inspect Buffs AA or a server
  rule), so the bot remembers what it cast. A spell asked for again within the first half of its duration is skipped
  with `Still on you: ...`, unless the player adds `force`.
- **What it offers:** only beneficial spells that land on the target. Single-target spells can go on pets too; group
  spells are offered only to members of your group. Self-only spells and spells for your own pet are left out. Newly
  found memorized buffs are offered by default; book spells, heals and the rest wait for you to tick them.
- **Memorize on demand:** a spell asked for that is only in your book is memorized into the spare gem (the last gem,
  or Settings > Spare gem), which forgets what that gem held. Casting stops while it memorizes. This needs the Modern
  UI, since the window does the spell book's clicks. If memorizing fails twice, Buffbot turns it off and says so.
- **Sit for mana:** while nothing is waiting, it sits. Casting stands you up.

## Installing

1. On Hailstone's login screen, click **Add-ons**, paste `https://github.com/projecthailstone/hailstone-buffbot`,
   press Look, then Install. The card lists what it asks to do, and it gets no more than that. (To install by hand,
   copy the `buffbot` folder into the `scripts/lua` folder of your Hailstone folder, so that you have
   `scripts/lua/buffbot/init.lua`. Hailstone 0.7.4 and older use `scripts/buffbot/init.lua`.)
2. In the game, type `/lua run buffbot`. The window opens and the bot starts **paused**. Check the Spells page, then
   press **Start**.
3. Hide or show the window with `/buffbot`, or from the EQ menu: **Plugins > Buffbot**.

The window is drawn for the Modern UI. Settings are kept per server and character in `scripts/config/buffbot/`.

## Commands

| Command | |
|---|---|
| `/buffbot` | show or hide the window |
| `/buffbot on`, `/buffbot off` | start or pause answering tells (pausing clears the queue) |
| `/buffbot clear` | empty the queue |
| `/buffbot menu` | show in chat the menu players get |

## For server owners

Buffbot is an ordinary player script, so your `hailstone.cfg` decides whether it runs at all (`[scripts] player = on`
and the capabilities in `player_caps`). It needs:

- `read`: the spells, spawns and chat state
- `commands`: its `/buffbot` command
- `target`: `/target`
- `actions`: `/cast`, and the spell book for memorizing
- `move`: `/sit`, for mana and for the spell book
- `chat`: `/tell`, its answers
- `events`: reading the tells and the cast results
- `ui`: its window

It speaks only by tell, only to players who sent it one, and never more than your chat limit allows.

## Releasing

```sh
tools/release.sh 1.0.0             # runs the tests, packs and signs into release/v1.0.0/
tools/release.sh 1.0.0 --publish   # the same, then a GitHub release of this repository
```

The script's header lists what it needs: a client checkout with `hailstone_sign` built, and the add-on key. Keep
signing with the same key: a player's client pins the first key it sees and refuses an update signed with another.

## Licence

MIT (see `LICENSE`).

## Development

The rate limiter, the request parser, the menu, the queue and the spell rules are tested with plain Lua 5.5 (5.4
works too):

```sh
lua5.5 tests/run.lua
```

These tests don't cover `buffbot/init.lua`, which talks to the game, or the window. Try them in the client.
