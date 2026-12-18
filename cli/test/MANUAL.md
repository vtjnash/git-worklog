# Tests that need a terminal

What the suite cannot run: it has no TTY, no tmux server of the user's, no
GitHub it may write to. Each test here says what to do, what passing looks
like, and when it last passed and where. Run one when its code moves; a new
one is written here when a TODO item under *Unverified* is first tried, and
the TODO line goes.

Last full pass: **2026-09-21**, VS Code Remote-SSH from a Mac (xterm.js),
with Terminal.app and a tmux of the user's own for the title and width
checks; bundled tmux 3.5.1 client and server. What the pass turned up was
fixed the same day, in the commits after the one that added this file;
what remains is in TODO.md under *Unverified*.

## 1. Key bytes

In a plain shell, `cat -v`, then the keys with a space between each.

| key | bytes |
|---|---|
| ↑ ↓ ← → | `^[[A ^[[B ^[[D ^[[C`, or `^[OA`… - both decode |
| PgUp PgDn | `^[[5~ ^[[6~` |
| Home End | `^[[H ^[[F` or `^[[1~ ^[[4~` |
| Shift-Tab | `^[[Z` |
| Alt-e Alt-b Alt-f | `^[e ^[b ^[f` |
| Alt-← | `^[[1;3D`, `^[^[[D` or `^[b` - all three decode |

Alt-Backspace cannot be seen this way: `cat` runs in canonical mode and the
DEL erases the ESC before it. It is checked in the composer (5b). Fail is
Alt-e arriving as a composed character - a Mac terminal whose Option is not
Meta - which leaves `^o` as the way to the editor.

*2026-09-21*: pass. VS Code with `macOptionIsMeta` sends `^[e` **and** leaves
the dead accent pending, so a single `⌥e` printed `^[e´` and the `⌥b` after
it `∫`; alone, `⌥b` is `^[b`. Nothing of that reached the composer (5c).
VS Code keeps PgUp/PgDn for its own scroll and never hands them over, so
those two rows pass by construction there (`controller.jl` decodes `5~`/`6~`
and every pager binds `K_PGUP`/`K_PGDN` beside `space`/`b`).

## 2. SIGWINCH

- **the frame**: `wl`, `h` on a pull request, drag the terminal narrower
  and wider without pressing a key. Pass: the frame redraws to each size on
  its own; crossing 150 columns switches side-by-side and stacked.
- **a hosted pane**: `t`, `tput cols`, resize, `tput cols` again. Pass: the
  second number is the new width and the shell redrew inside the new box.
- **a pty that never sends the signal**: stand in with the signal blocked
  across `exec` -
  `python3 -c 'import signal,os; signal.pthread_sigmask(signal.SIG_BLOCK,[signal.SIGWINCH]); os.execv("cli/bin/wl",["wl"])'`
  - open a thread, resize. Pass: nothing moves until the next key, which
  draws the new size with no fragments of the old frame.

*2026-09-21*: all three pass.

## 3. The title

- **follows the cursor**: the terminal's tab or title reads `wl <repo>#<n>`
  and changes with `j`/`k`; the title bar row says what the number is of.
  VS Code shows the sequence only with `terminal.integrated.tabs.title` set
  to `${sequence}`; tmux and Terminal.app show it as they are.
- **through a dialog**: `q` then `n`; `t` into the checkout question and
  out. Pass: the title stays on the item.
- **inside tmux**: `tmux new -s x cli/bin/wl`; `tmux display -p
  '#{pane_title}'` from another pane, or the status bar's right end if
  `status-right` still shows `pane_title`.
- **after exit**: `q`. Pass is the old title back at once (a terminal with
  a title stack), or the `wl` title standing until the next prompt takes it
  back (xterm.js). Fail is a wrong title at the next prompt.

*2026-09-21*: pass in Terminal.app and tmux; VS Code needs the setting
above; after exit it was back at bash's title.

## 4. OSC 8 links, OSC 52 copy, scrolling a pane

`tmux display -p '#{version}'` says which server renders `capture-pane`;
OSC 8 through it needs 3.4.

- **links in the frame**: the item's number in the title bar, a comment
  header, a url in the prose - each ⌘-clickable, each to the right page
  (a header to its own permalink).
- **copy three ways**: `⇧j` `⇧j` `y`; a double click on a word; the `⧉` at
  the right of a header. Paste after each. OSC 52 is off in some terminals
  (Terminal.app), which is the terminal and not a fail.
- **through a pane**: in a `t` shell,
  `printf '\e]8;;https://example.com\e\\a link\e]8;;\e\\\n'` and
  `printf '\e]52;c;%s\a\n' "$(printf 'from the pane' | base64)"`. Pass: the
  link is clickable through the captured frame, and a paste gives the text.
- **scrolling back**: `seq 1 500`, wheel up over the pane. Pass: the pane
  scrolls back in copy-mode with tmux's `[n/500]` at its top right, the
  frame's title row and borders stay put, `q` returns to the prompt.

*2026-09-21*: all pass in VS Code; copy fails in Terminal.app as expected.
Found on the way: Terminal.app drew the frame with the right border off
every row unless `wl` ran under tmux - the erase after a full row, taken
from the pending-wrap cell - fixed the same day (`frame_bytes`) and seen
right in Terminal.app after.

## 5. The composer, the editor, and leaving

- **`^s` is a key**: `C`, and with the composer empty, `^s`. Pass: the
  status says `nothing to send — esc cancels`; the screen freezing is IXON
  still on (`^q` unfreezes).
- **`⌥⌫`**: type `one two three`, `⌥⌫` leaves `one two `; `⌥←`/`⌥→` move by
  word, `⌥d` kills forward.
- **`⌥e` and `^o`**: with text in the composer, each opens `$EDITOR` on it,
  the frame gone while it is up, and returns with the edit and a clean
  redraw. Look for a stray character (a dead-key accent) in the editor's
  buffer or in the composer afterwards. Esc, `y` to discard.
- **`o`**: on a pull request with a checkout, the worktree opens in `code`;
  under `d` on a diff line, the file at that line - the diff editor at it
  with the `vscode/` extension installed.
- **raw mode on abnormal exit**: `kill -TERM` the `wl` julia from another
  terminal. Pass: normal screen back, prompt there, typing echoes, no
  `reset` needed. Then close the terminal tab on a running `wl`: no julia
  left in `pgrep -af julia`.

*2026-09-21*: all pass; no stray accent seen.

## 6. `u` end to end

`u`. The title bar's right end says `refreshing …` and the browser stays
live - `j`/`k`, `h` - for the ~25s; one ~100 ms hitch at the corpus write is
expected. When it lands: the report on the status row, the fetched time now,
the list re-sorted with the new on top. `wl log` afterwards prints what the
run said.

*2026-09-21*: pass.

## 7. `session ended` over an empty frame

The burst that blocked the control-mode reader (DESIGN, tmux). In a `t`
pane: `less README.md` and page through; `git log` and page through; an
editor opening on a file; `seq 1 20000`. Pass: the pane survives all four,
`^]tab` still swaps to the thread and back, and the status never says
`session ended` - and when it does, it says why after the colon.

*2026-09-21*: pass.

## 8. The forwards across a reconnect

- **before**: `t`; `ls -l $XDG_RUNTIME_DIR/wl/`, `ssh-add -l`, `code
  --version`. The links name this login's sockets, the agent answers, `code`
  answers. `^]q`.
- **the login goes stale under a running `wl`**: with `wl` still up,
  *Developer: Reload Window*; VS Code hands the terminal back with `wl` in
  it and its environment naming abandoned sockets. `t` on the same item goes
  straight into the pane, and the status says what is not live. `^]q`, `q`.
- **a fresh `wl` re-points the links**: a new terminal, `wl`, `t` into the
  same old pane. The links now name the new sockets; `ssh-add -l` answers;
  `ssh -T git@github.com` authenticates; `code README.md` opens in this
  window; nothing on the status about a missing agent.

*2026-09-21*: pass; the stale case said `no live VS Code to open it in`.

## 9. `y` on the checkout question, against GitHub

Needs a registered checkout (`wl repos`) with pull requests; each case goes
through `gh` for real. `t` on the named kind of item; `git worktree remove
-f -f` (they are locked) and `git branch -D` afterwards.

- **a PR into a copy on master**: someone else's PR, head never fetched, the
  main copy on `master`. The question shows `now on  master`, the head and
  the changes, and `y runs  gh pr checkout <N>` set apart below them. `y`:
  the shell opens on the PR's branch.
- **a fork's branch into a fresh worktree**: a fork PR whose branch name is
  not here; `w`, `+ a new worktree …`, a path. gh makes it (`git worktree
  list`), the shell opens in it on the branch; no `invalid reference`.
- **a fork's PR named like a branch here**: a fork PR whose head is
  `master`. The worktree is on `pr<N>/master`, your `master` untouched, and
  `git rev-parse --abbrev-ref @{u}` there is the right remote's branch.
- **your own branch that moved on the remote**: local `<b>` behind
  `origin/<b>`, the copy on something else. `y` checks out `<b>` at the
  remote tip.
- **the lease line**: absent on every question while
  `push.useForceIfIncludes` is on; `git config push.useForceIfIncludes
  false` in one checkout, and the question there carries the line, naming
  the right remote and branch. `--unset` after.
- **a branch two remotes carry**: `origin/<b>` and `<fork>/<b>`, no local
  `<b>`; `w`, new worktree. Made from the project's remote, no refusal;
  `@{u}` is `origin/<b>`.
- **the fast-forward offer, and none for a rewind**: a copy on your PR's
  branch. *Left behind*: `git checkout --detach; git branch -D <b>; git
  branch <b> origin/<b>~1; git checkout <b>` (the delete drops the reflog);
  `t` asks to fast-forward and `y` moves it. *Rewound*: `git reset --hard
  HEAD~1` (the reflog remembers); `t` opens the shell with no offer.
- **a changed file in the way**: copy on `master`, an uncommitted edit to a
  file the PR changes, `y`. The shell opens anyway on `master`, git's
  complaint first on the status row.

*2026-09-21*: all pass; the fork's `@{u}` was `origin/<branch>`. Found on
the way and fixed the same day: the report after `y` landed on the
browser's status row, which the pane covers (now on the pane's footer too);
a worktree on a same-named branch of *another* fork's PR was taken by name
(now refused when git and the item disagree about whose it is); the
question's `git status` wanted the head, ahead/behind and the lease's
answer (now there); the lease line names the `git config` that fixes it,
and the box wraps its notes. The next pass should see each of those.

## 10. The `pull/N/head` refspec

A PR whose head is not local (`git cat-file -t <sha>` fails). By hand:
`git fetch --quiet --no-write-fetch-head --no-auto-gc origin pull/<N>/head && git
cat-file -t <sha>` says `commit`, and `.git/FETCH_HEAD`'s mtime is
unchanged. Then `p` in `wl` on another such PR with a push since it was
read: the push's diff is drawn and the new head is now local.

*2026-09-21*: pass - the first spec answers on its own; the bare sha is the
fallback it was meant to be.

## 11. `p` against a rebase whose base moved

In a checkout with a PR branch of yours: `git update-ref
refs/remotes/origin/master origin/master~30`; fetch the real master, rebase
the branch onto it, `git push --force-with-lease`. In `wl`, `R` then `p`.
Pass: the branch's own commits, not the thirty the rebase pulled under it;
`git rev-parse origin/master` is the current tip afterwards.

*2026-09-21*: pass.

## 12. Judgement, after real use

Not pass/fail; asked once the program has been lived in.

- Owning the mouse, with `m` to give it back: is `m` reached for constantly?
- 150 columns as the split threshold: right?
- Does any lane want an order of its own, or is `w`'s cycle enough?

*2026-09-21*: the mouse trade holds, 150 holds, `w` is enough. One ask, in
TODO: a list row two high for the longer titles, which are cut at about half.

## 13. `C` on a deleted line, against GitHub

In `d` on a pull request of yours, a `-` line; `C`, a comment, `^s`. Pass:
the thread lands on GitHub on the left side at that line of the base -
a `LEFT` thread, numbered against the base, not the head - and shows in the
diff under the line it was written on.

*2026-09-24*: pass.

## 14. The pane, the diff's headers, the worktree list and `tz`

- **the pane follows**: the first item's pane is there at startup, and it
  follows a snooze, a `;` answer and `h` from the worktree list; what `x`,
  `e` and `z` say stays until the next key.
- **the loaded stamp**: `loaded 14:02` on the thread's and the metadata's
  bottom borders reads against the border in both themes, and says
  `reloading …` over a stale copy.
- **the diff's headers**: in the two `-256` themes, hunk headers are blue, a
  new file's grey and a review comment's darker, and the cursor still shows
  on each.
- **`"`**: `tab` goes worktrees → active → branches, and the `+ new
  worktree` row makes one by click and by `↵`.
- **`tz`**: `tz = "America/New_York"` draws EDT in summer and EST in
  winter, in the thread and in `wl` alike.

*2026-09-24*: all pass.

## 15. Adopting a branch made in a shell

`t` on a pull request; in the shell, `git switch -c <new>`. Then `"` and
`a` on that worktree's row, with the shell still running. Pass: `adopted
<repo>#<new>` - not `… is a pull request already` - and the key line of
both lists names `a adopt`; `a` again releases it. From the shell, `wl
adopt` does the same for the branch checked out there, and says `released`
the second time.

*2026-09-24*: pass.

## 16. `T` after `claude` exits

In a `T` pane, exit `claude`. Pass: its farewell stays on screen as it
was (tmux's `Pane is dead` line under it until 2026-10-14; see 35), the
footer says `exited with status 0 · q clears it` within about a second, and
`q` closes the pane and ends the session - as after `exit` in a `t` shell.
Fail is the footer never changing, or the pane taking no key but `^]K`
(DESIGN, tmux: a child that exits keeps its pane).

*2026-09-25*: pass, as it then was - `session ended`, and any key closed
the pane. *2026-10-14*: pass as it reads now, with the pane kept - see 31.

## 17. The theme follows the terminal's dark or light

Launch `wl` in a terminal whose colour scheme is the opposite of the theme
`config.toml` names, then switch the terminal's scheme while it runs - with
a thread open, and again with a `T` pane focused. Pass: the colours follow
each switch, the thread keeps its place, and nothing is typed into the
pane. A terminal that does not answer `CSI ? 996 n` keeps the configured
theme, which is also a pass.

*2026-09-25*: pass - it follows, where the terminal answers.

## 18. `o` on a notice

Put the cursor on a notice - `'` then the firehose, or `f` and kind
`notices` - and press `o`. Pass: the notice's link opens in a browser -
through `code --openExternal` from a Remote-SSH terminal, the desktop's
opener locally - and the status row says `opened <url>`; with neither, it
says the link was copied. The links themselves are DESIGN's GitHub 17.

*2026-09-26*: pass.

## 19. A drag in a pane, and in the thread

In a `t` pane running a shell, with history to scroll (`seq 1 2000`, and a
line long enough to wrap, `seq -s x 1 60`), then in `less`:

- A drag highlights as it goes, the cursor following its end, the footer
  saying `copy mode`; letting go pastes elsewhere as what was highlighted,
  a wrapped line whole and none of the pane's border.
- Held past the top or the bottom without moving, it goes on scrolling at
  a steady rate (`[mouse] drag_scroll_rows_per_second`), and stops when the
  pointer is back over the pane; moving across out there does not hurry
  it. The same in the thread, over a long one or a diff: the selection
  grows a row at a time, and `y` copies every row it went over.
- The wheel during a drag moves the view; after the copy the view stays
  put, and a key returns to live.
- A click alone does nothing. `vi`, `nvim` or a `mouse on` tmux in the pane
  gets its own clicks and drags.
- With emacs `mode-keys` (`tmux set -w mode-keys emacs` in the pane, whose
  `$TMUX` is wl's server) the cell under the drag's end is not selected,
  and with vi it is; either way the paste is what was highlighted. The
  cursor's own block hides that cell's highlight, so read the cell before
  it.
- `^]m` in a pane with no thread drawn beside it - a terminal under 150
  columns - gives the terminal its own selection back, the footer saying
  so, and `^]m` again takes it. That reaches the browser's `m`; the pane's
  own branch for no browser under it at all (`v.beside === nothing`) is
  reached only by the suite, since every way to a pane is through the
  browser.

*2026-10-01*: pass, at 40 rows a second; the drag first scrolled only on
motion, and the thread not at all, both fixed the same day. A nested tmux
with `mouse on` highlighted only the cell under the pointer when dragged,
as though the press had not been seen; neovim in the same pane drags
properly, so taken as the nested tmux's, and not chased.

## 20. The command pipe, and the pane's keys

The suite drives both against the bundled tmux, with no terminal and no
`claude`. By hand, with the bundled tmux and with a server of your own:

- `T`, let the agent stop, go back to the list: the row turns unread within
  about a second, with no `wl-` listing on a clock (the pipe's
  subscription). `e` clears it.
- `tmux -L wl ls` shows `_wl-ctl-<pid>` while a session of ours is up; it goes
  when the last one is killed (`^]K`), when `wl` quits, and when `wl` is
  `kill -9`ed.
- `^]q`, `^]K`, `^]a` and back, `^]r`, `^]]` into `cat -v`, `^]?`; `^]tab`
  with more typed in the same burst, which must not reach the child; `v` on
  an item, edit, quit the editor: the note is saved.
- With the thread beside a `T` pane moved to another item: `^]h` puts it
  back on the agent's item, `^]t` opens the shell in the agent's worktree
  without asking which copy, and `^]j` scrolls what is shown.
- 4 and 7 again whenever the pipe's code moves: the clipboard is relayed by
  the sync, not the reader, and a pane wakes through its own watch.

*2026-09-29*: pass. The run turned up the drag that scrolled only on motion
(19).

## 21. A right or middle click, then a drag

Right-click - the terminal's menu and all, then dismiss it - and drag: in
the list, in a `t` pane and in a `T` pane; again with a middle click. Pass:
the drag selects every time. Fail is drags no longer being reported until
`m` is pressed twice, which is what the loop now does itself on such a
press (`menu_press`).

*2026-10-01*: pass, VS Code.

## 22. Shift- and ctrl-PgUp/PgDn in a shell pane

In a `t` pane with history behind it: each pages back and forward through
it, the footer saying how far back, and none of `5~` at the prompt. In
`less` or `vim` they are the child's. A terminal that keeps one for its own
scrollback never sends it - `cat -v` in a plain shell prints nothing for
it - and that one passes by construction.

*2026-10-01*: pass, VS Code: ctrl pages; shift is VS Code's own and never
arrives (`cat -v` prints nothing); `less` and `vim` get both.

## 23. `T` asks first

On an item with no agent: the prompt, `tab` to the picker and back with the
title changed, `↵` with words and the agent's first turn starting on them,
`↵` with none, escape. And `^]T` from a shell pane: the shell's pane is gone
from the stack after (`^]q` once reaches the browser).

*2026-10-05*: pass.

## 24. The filter pane's foot

The sentence follows the cursor, wraps in three rows at a narrow list, is
not there below 20 rows, and a click on it toggles nothing.

*2026-10-05*: pass.

## 25. The fixed menus, and pickers that start on the choice

`'`, `s`, `;` and `A` (on a pull request): no query row, the hint `0-9
picks · ↑/↓ move · ↵ pick · esc cancel`, a letter does nothing, a digit
picks its row (`2` in `s` is 3 days), and the arrows, `↵` and escape do
what they say. `;` `2` on an item with a milestone opens on its `[@]` row,
and `↵` says "already"; with none, on `[@] none`. `T`, `tab`, a second
agent, `tab` again: the cursor is on that agent.

*2026-10-06*: pass.

## 26. The worktree and branch lists' columns

`"` at about 120 columns: each header word over its column. Below about 94
the `tip` column goes with its dates and nothing else moves; at 80 the pull
request keeps some room. A long branch is cut in the middle and stays in
its column, in the accent; the date and upstream are dim; the cursor's bar
is the full width; an agent's title line is under the worktree's name.
`tab` twice: `●` under `at`, and the names under `branch`.

*2026-10-06*: pass.

## 27. Help's key column, the metadata pane, and `wl`'s comment bodies

`?`: the keys in a column of their own colour, two spaces before what they
do, and a long description wrapped under itself, not under the key. The
metadata pane: the names dim, a long value wrapped at the value column, and
each line ending at its text rather than at the pane's edge. A comment body
printed by `wl`, with code and a table in it: as before, and no blanks at
the end of a line.

*2026-10-06*: pass.

## 28. `M` on a pull request in a stack

The bottom one of a stack: the pane's `mergeable` row says `via stack`, in
yellow; `M` opens the composer on GitHub's message with `in a stack` on the
second row of its note, and `^s` copies the message, to paste on github.com,
rather than merging.

*2026-10-06*: pass.

## 29. A refused merge keeps the message

Push to the branch while `M`'s composer is open, then `^s` `y`: GitHub
refuses it, and the dialog offers `r`, the composer again with the words in
it, and `y`, which copies them.

*2026-10-06*: pass.

## 30. The pane's `stack` row

After a refresh, on a pull request in a stack: `stack  2 of 3 with base
#63469` on julia#63471, and the branch at the bottom - `1 of 2 with base
main` on llvm#220634.

*2026-10-06*: pass.

## 31. A pane whose child exited

The suite drives it against the bundled tmux with `echo` for a child, no
terminal and no `claude`; this is the same by hand.

- 16 again, as it now reads: exit `claude` in a `T` pane, and `exit` in a
  `t` shell. The screen stays, the footer says `exited with status 0 · q
  clears it` within about a second, `q` closes it.
- `T`, `^]q`, and have the agent exit while the list is on screen (`kill`
  it from a shell): within about a second the item pane says `agent
  exited` under `running`, and `"` shows its `T` on the badge with
  `exited` on a line under the worktree. The row is not unread for it, and
  `e` on it changes none of that. `T` shows what it said last; `q` closes
  it, and `T` again asks for a prompt and starts another.
- On a wide screen, `T` on an item whose agent is `waiting on you`: within
  about a second of the pane opening, the thread beside it says `agent`
  with no `waiting on you`, with nothing pressed. And from `"`: `T` on a
  row whose badge is lit, `q` back out - the badge is off, and after `q` in
  an `exited` pane its line is gone, without `r` (2026-10-07; both stood
  until the next `T` or `r`).
- `exit` in a `t` shell and `^]q` at once, before the footer has said
  `exited`: the session is gone - no `exited` under `running`, no badge in
  `"` - and `t` starts a fresh one (2026-10-07; it stood, and took a second
  `t` and `q`).
- `exit` in a `t` shell, wait for `exited with status 0 · q clears it`,
  then plain `q` and `"`: no row for it, no badge (2026-10-08; it stood,
  since the first key after the exit was still read raw and popped the
  pane without closing it).

*2026-10-14*: pass.

## 32. The mark in front of a list row

`⊙` an issue, `⑃` a pull request, `⎇` an adopted branch, `·` a notice; and
a square after it, green open, grey draft, purple merged, red closed. Pass:
each glyph is there in the terminal's font and not a box (`⑃` is the likely
one to be missing); each is one column wide, so the refs line up and the
right border is straight; and the colours are readable on the cursor's row
and with the list quiet (`tab`). A terminal that draws East Asian ambiguous
characters wide would put `⊙` in two columns; none here does.

*2026-12-11*: pass, VS Code from a Mac (xterm.js).

## 33. The mouse, after a terminal is reattached

In VS Code with `wl` open, *Developer: Reload Window*, or let Remote-SSH
reconnect. Back in the terminal, without pressing anything:

- click a row in the list, at a column past 77 as well. Pass: the cursor
  lands where clicked, no stray keys act, the mouse stays on (no `mouse off`
  in the status line), and a drag selects.
- the same in a `t` pane running `cat -A`. Pass: a drag is copy mode, and
  nothing of `^[[M` is printed.

Fail is every click coming as X10, which it did until `m` was pressed twice
(2026-11-07): VS Code's restore replays `?1002h` and not `?1006h`.

*2026-12-18*: pass.

## 34. A hunk's function, and its header pinned

Under `d`, on a diff with a hunk taller than the pane:

- each hunk's header is `file  @@ 12,5 @@  +3 -1`, and the function git
  names over it is on the row below, in the column the hunk's lines are in,
  quiet.
- `j` into the tall hunk. Pass: once the header scrolls off, the pane's
  first row is `▾ file  function  +3 -1` in the hunk's background, no `@@`,
  and the row under it is the next row of the hunk.
- `k` back up to the row just under the pin. Pass: the window comes one row
  down, and the cursor is never hidden under the pin.
- click the pin. Pass: the cursor is on the header, and `↵` folds it.
- over a thread hung under the hunk the pin is still the hunk's; on the
  thread under `h` there is none.
- `[` takes the function row away and keeps `+3 -1` beside `↑10`; `]` keeps
  the row.

*2026-12-18*: pass.

## 35. An exited pane scrolls back and copies

Exit `claude` in a `T` pane, or run `seq 1 100; exit` in a `t` shell. Pass:

- the screen stays as it was, with no `Pane is dead` line under it; the
  footer says `exited with status 0 · q clears it`.
- the wheel scrolls back through what it said, with `n rows back of m` in
  the footer, and `⇧PgUp` too.
- a drag selects as over a shell, and letting go copies it to the clipboard.
- a typed letter does nothing but bring the view back to the end; `^]d` and
  the rest go to the thread beside it as before; `q` ends it.
- in a box shorter than the pane's 24 rows, a child that said one line and
  exited shows the line on its first row, not blanks.

*2026-12-18*: pass.
