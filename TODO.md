# TODO

What needs doing now. Shipped work is in `git log`; why things are shaped as
they are is in DESIGN.md; what is blocked or undecided is in LATER.md. An item
leaves by being done - or, under *Unverified*, by being run in a real terminal,
when its write-up goes to `cli/test/MANUAL.md` and the line here goes.

## Next quick issues

- [ ] performance issue:

* on local:jn/tsa-struct-sibling, rending diff takes hours, because the base repo was wrong, so the diff was gigantic. Is there something we should do to wrap eagerly but style only what is visible?

    #12 julia_word_marks_0 () at /home/vtjnash/git-worklog/cli/src/browse/markdown.jl:159
    #13 0x00007a826240ee5e in julia_hunk_words_0 () at /home/vtjnash/git-worklog/cli/src/browse/markdown.jl:250
    #14 0x00007a82622d1edb in julia_nodelines_0 () at /home/vtjnash/git-worklog/cli/src/browse/markdown.jl:539
    #15 0x00007a8262283fdd in julia_#rows#354_0 () at /home/vtjnash/git-worklog/cli/src/browse/markdown.jl:733
    #16 0x00007a8262449318 in rows () at /home/vtjnash/git-worklog/cli/src/browse/markdown.jl:652
    #17 julia_detail_pane_0 () at /home/vtjnash/git-worklog/cli/src/browse/frame.jl:47

- [ ] **`p` on a stacked pull request whose base was rebased shows the
      base's old commit as `gone`.** julia#63576 (2026-11-09): the old side
      is `base_sha..done_head`, and the base pull request's commit as it
      stood at the mark is not in today's base - it was rewritten - so it
      counts as this pull request's. Recomputing the old side against the
      new base should be about as accurate as recording the base's sha
      beside `done_head` at `e`, and needs nothing stored: drop each old
      commit whose patch is in the new base (`git rev-list --cherry-pick
      --right-only base...old`, or `git cherry`), and measure the old side
      from the last commit dropped. Doing that misses only a base commit
      that was changed, not just moved, by its rebase.

- [ ] **Closing a `t`/`T` session offers to give the copy back.** When `q`
      ends the session, offer to check out the base there, `origin/master`
      (`repo_default` through `base_name`, not `origin/HEAD`), which
      effectively unpins the copy from the item: no branch of the pull
      request is checked out there, so the next `t`/`T` on any item can
      take the copy without a takeover. That mostly matters for a pull
      request that has closed or merged, whose branch is going nowhere.

## Unverified

- [ ] **Each list row is marked with its kind and state.** `⊙` an issue,
  `⑃` a pull request, `⎇` an adopted branch, `·` a notice; and a square
  after it, green open, grey draft, purple merged, red closed. Look for: the
  glyphs there in the terminal's font and not a box (`⑃` is the likely one to
  be missing), each one column wide, so the refs line up and the right border
  is straight; and the colours readable on the cursor's row and with the list
  quiet (`tab`).

- [ ] **A reattached VS Code terminal keeps the mouse.** In VS Code with wl
  open, *Developer: Reload Window* (or let Remote-SSH reconnect). Back in
  the terminal, without pressing anything, click a row in the list, at a
  column past 77 as well: the cursor lands where clicked, no stray keys act,
  the mouse stays on (no `mouse off` in the status line), and a drag
  selects. Then the same in a `t` pane running `cat -A`: a drag is copy
  mode, and nothing of `^[[M` is printed. Before, every click after a
  reattach came as X10 - VS Code's restore replays `?1002h` and not
  `?1006h` - until `m` was pressed twice (2026-11-07).

- [ ] **A hunk says its function under the header, and stays named on the
  top row.** Under `d`, each hunk's header `file  @@ 12,5 @@  +3 -1` has
  the function git names over it on the row below, in the column the
  hunk's lines are in, quiet. `j` into a hunk taller than the pane: once
  the header scrolls off, the pane's first row is `▾ file  function  +3
  -1` in the hunk's background, no `@@`, and the row under it is the next
  row of the hunk. `k` back up to the row just under the pin brings the
  window one row down, never a cursor hidden under it. A click on the pin
  lands on the header (fold with `↵`). Over a thread hung under the hunk
  the pin is still the hunk's; on the thread under `h` there is none. `[`
  takes the function row away and keeps `+3 -1` beside `↑10`; `]` keeps it
  (2026-10-15).

- [ ] **An exited pane scrolls back and copies.** Exit `claude` in a `T`
  pane, or run `seq 1 100; exit` in a `t` shell. The screen stays as it
  was, with no `Pane is dead` line under it - the footer says `exited with
  status 0 · q clears it`. The wheel scrolls back through what it said,
  with `n rows back of m` in the footer, and `⇧PgUp` too; a drag selects as
  over a shell and letting go copies it to the clipboard; a typed letter
  does nothing but bring the view back to the end; `^]d` and the rest go
  to the thread beside it as before; `q` ends it. In a box shorter than
  the pane's 24 rows, a child that said one line and exited shows the line
  on its first row, not blanks (2026-10-14; it was a frozen screenshot,
  and the trim around tmux's line is gone with the line).

## Bigger tasks

- [ ] **A preview of the session under the cursor in `"`.** Once the cursor
      rests on a row (the pane's `LOAD_AFTER` dwell), `capture-pane -e` its
      session down the command pipe (about 0.1 ms) and draw the screen beside
      the list where there are 150 columns, the split `t`/`T` use, and its
      bottom rows under the list where there are not. The agent's session
      when the row has one, else the shell's; `tab` is the modes', so a key
      of its own if the other is wanted. Colours and links come through
      `capture-pane -e` as the hosted pane's do (`iframe_sync!`).
- [ ] Is it worthwhile to prefix keys with numbers for repeating (e.g. 6j for down 6), for kjnN? But we might want numbers for other hotkeys.
- [ ] **Copy mode's screen from tmux.** `capture-pane -M` (tmux 3.6, and
      tmux_jll is 3.7c now) reads copy mode's screen, selection drawn, where
      TermIFrame paints the selection itself, rewriting the escapes of a
      pane's rows in `paint_selection!`/`reverse_cells` - the one place
      anything edits them. With `-M`, both go, and a pane's rows are tmux's
      from end to end.
- [ ] **Other languages' code blocks, through Highlights as a TermInput
      extension.** Highlights 0.6.3 no longer imports Pkg
      (JuliaDocs/Highlights.jl#103). The extension would use only
      `highlight_tokens(grammar_jll, code)`: its byte ranges and tree-sitter
      captures are already what `highlight` answers. Highlights' themes and
      formatters stay unused, so it does not need StyledStrings first. To
      settle, and TermInput's premises may change for them:
      - The hook. One method per `MIME` cannot be both the extension's and a
        host's, and a catch-all overwrites the stub. Perhaps a language
        becomes a value looked up in a table of highlighters, rather than a
        type.
      - The grammar. Use one only if the host has already loaded it, never
        Highlights' `resolve_language`, which `Base.require`s by name at run
        time.
      - The faces. Map captures to the face names JuliaSyntaxHighlighting
        uses (`function.call` to `funcall`), falling back by prefix, so one
        `[code]` table colours every language.
      - Whether wl loads it is a separate decision. Measured 2026-10-02 with
        `latency.jl`: `import Highlights` in `Worklog` (bringing TreeSitter,
        tree_sitter_jll, AbstractTrees and CEnum; JSON is already ours) moved
        the wrapper's load from 0.79s to 0.81s and the first thread from
        1.13s to 1.17s. That is with no grammar loaded and nothing
        highlighted; a grammar and its first query are still to measure, and
        so is whether TreeSitter trims.
      - Upstream, separately: Highlights could answer an `AnnotatedString` of
        capture-named faces, as JuliaSyntaxHighlighting does. Then the
        extension would just read annotations, like `TermInputHighlightExt`.

## Trim

`juliac --trim=safe` over `wl`: the plan, the counts and how to reproduce
them are in `TRIM.md`, under "The plan". What it needs from Julia itself is
under *Upstream* here.

## Upstream

- [ ] **File: `@nospecialize` on an argument with a default does nothing.**
      `f(a, @nospecialize(b) = nothing) = b` gives both of `f`'s methods a
      `nospecialize` mask of `0` - on 1.12.6, 1.13.0 and the 1.14 nightly -
      where `h(@nospecialize(a), @nospecialize(b) = nothing)` gets `1` on
      both: the argument with the default is dropped, silently. The form in
      the body, `@nospecialize b`, does mark it. Check for an existing issue
      first; then `thread_facts!` and `carry_mention!` (`refresh.jl`) can go
      back to one method each.

- [ ] **Running a subprocess does not trim.** `read(`echo hi`, String)`
      alone is 30 errors on 1.13 and 44 on 1.14, all in `process.jl`
      (`setup_stdios`, `close_stdio`, `rawhandle`, the `cancel` keyword).
      Everything `wl` does goes through `gh`, `git` or `tmux`, so nothing
      else here makes a trimmed `wl` run until this does. Check the nightly
      first; report it if it is still so.

- [ ] **File: `--trim` neither verifies nor compiles `Core._task`'s body.**
      Julia 1.14.0-DEV.3217 has `PartialTask`, and inlining attaches the
      body as `Core._task(f, size, ci)`, but `may_dispatch` (`verifytrim.jl`)
      does not list `Core._task`, so it passes unexamined, and
      `collectinvokes!` never queues the `ci`: `--trim=safe` verifies clean
      and the task dies at start, `MethodError(f=<closure>, args=())`. On
      1.13 only a concretely typed `:new` of the closure gets it compiled.
      Six lines reproduce it: `Task(() -> println(...))`, `schedule`,
      `wait`. Nothing under `test/trim/` starts a task. Drafts, the MWEs
      and the builds are in `.worktrees/h1trim/` (`julia-issue.md`,
      `http-issue.md`).

- [ ] **Drop `parse_gfm` once Julia aligns a plain column left.**
      JuliaLang/julia#63365 (open, RFC) makes `default_align` `:l`. When it
      is in the nightly this runs on, delete `gfm_table`, `GFM_FLAVOR` and
      `parse_gfm` (`ui.jl`), call `Markdown.parse` again, keep the alignment
      test in "a comment is drawn as GitHub draws a comment", and drop the
      bullet from DESIGN's "Julia's Markdown". If it lands as something else
      - a marker for no alignment - `markdown_rows` already draws anything
      that is not `:r` or `:c` left.

## Reading

- [ ] **The thread lists every action, not only the changes of state.**
      `activity` (`events.jl`) asks for closed, merged, reopened, draft and
      ready; it would add labels and milestones put on and taken off, and the
      rest of the timeline that says something (title, assignment, review
      requests, the base changed, the head force-pushed or its branch
      deleted). To read only: none of it joins the wake table. A comment
      removed is the hard one. GitHub has `CommentDeletedEvent`, but
      julia#65087 (2026-11-25) has none for an inline reply deleted after it
      was read, so that has to come from the cached thread against the one
      fetched. There the deletion took `review_at` back behind `moved_at`,
      which `movement` dates by the refresh clock: unread, said `reviewed`,
      with nothing to show for it.

- [ ] **A search match on a url footnote is marked loosely.** The footnote row
      shows an elided form of the url, so the match is placed against text that
      is not what was searched.

- [ ] **A short fenced block reads as a labelled block.** *Decide: whether a
      short snippet should be part of the sentence instead.*
      A fenced block is a node with its own header and fold state, so a
      three-line snippet gets the same furniture as a file.
