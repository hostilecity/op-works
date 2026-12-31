# OVERVIEW-STRIP: what needs the owner, in one strip

Implementation details for the GitHub issue with this key. Requirements: FR-1.4. Changes how [OVERVIEW-V2](overview-v2.md) shows what needs him, not what counts.

The owner found the "1 thing needs you" section helpful but didn't like its look (2026-12-31). Of three directions, a headline, a column and a strip, he picked the strip: "definitely C". Mockups: [`overview-v3.html`](../../mockups/console/overview-v3.html), with [five things](../../mockups/console/overview-v3-many.html), [opened](../../mockups/console/overview-v3-open.html), [a change to approve](../../mockups/console/overview-v3-approval.html), [all well](../../mockups/console/overview-v3-clear.html) and [something not checked](../../mockups/console/overview-v3-unchecked.html).

## The strip

- **The title is "Overview".** The bell has the count.
- **One line:** the most urgent thing, what more there is to say of it, and its link right after the words. Red for a failure, blue for an approval, amber for what can wait; its mark and, for screen readers, its level when it is a failure or a warning, say it too.
- **"4 more need you"** at its end opens the rest under it, every one, in the same order. With two things it says "1 more needs you", with one it isn't there. It is a `<details>`, so it needs no script, and it is closed when the page loads. There is no "Show more" any more.
- **On a phone** the link goes under the words, and "4 more need you" under that.

## With nothing to do

- "Everything is running well" under the title, with a green mark, by OVERVIEW-V2's rules.
- When something wasn't checked, or a check failed, the line says "Nothing needs you" and what, without the mark. With things to do, what wasn't checked is still said under the title.

## To build

- `needs_you.by_urgency` stays the source, so the strip and the bell count the same. A thing's words stay those of `overview_thing`.
- A live refresh keeps the strip open if he opened it: the page morphs, and would close it otherwise.
- Capacity and Activity stay as they are. The first-run Overview (FIRST-RUN) does too, but the worker that isn't running is said there in the same strip.

## As built

- `pages/_needs_you`, `OverviewHelper` (`overview_state`, `overview_mark`), `.strip` in `application.css`. `?show=all` is gone: it opens the page as it is.
- The link's name for screen readers says what it is for: "Look into it: lb is off".
- With no instances yet the line is "Nothing needs you", without the mark, as before.
