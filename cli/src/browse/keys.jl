
# --- interaction -----------------------------------------------------------

"Node index owning the cursor row, so folding works from anywhere in a body."
function curnode(st::BState, w::Int)
    rs = rows(st.nodes, w)
    isempty(rs) && return 0
    rs[clamp(st.nrow, 1, length(rs))].node
end

"Row index of node `i`'s header - where the cursor lands after folding."
function headerrow(st::BState, i::Int, w::Int)
    rs = rows(st.nodes, w)
    j = findfirst(r -> r.node == i && r.header && r.part == 0, rs)
    j === nothing ? 1 : j
end

"Move the cursor to the next (`+1`) or previous (`-1`) node header."
function jumpnode(st::BState, dir::Int, w::Int)
    rs = rows(st.nodes, w)
    isempty(rs) && return
    hdrs = [j for j in eachindex(rs) if rs[j].header && rs[j].part == 0]
    isempty(hdrs) && return
    st.nrow = if dir > 0
        something(findfirst(>(st.nrow), hdrs), length(hdrs)) |> i -> hdrs[i]
    else
        something(findlast(<(st.nrow), hdrs), 1) |> i -> hdrs[i]
    end
end

render(st::BState, w::Int, h::Int) = render_frame(st, w, h)
# The `/` query's caret, where the frame just drawn put it.
viewcursor(st::BState, ::Int, ::Int) = st.typing ? st.caret : nothing

"""Adopt whatever woke us - a finished fetch, or a file somebody else wrote.

Bitwise `|` and not `||`: each of these has to run whichever way the ones before
it answered, and what comes back is whether the frame is now wrong. Starting a
load is not in here: the controller runs `settle!` after this, as after every
event, and a held load's wake is retried there.
"""
onwake!(st::BState, ::Any) = collect_pending!(st) | collect_meta!(st) | due_refresh!(st) |
                             reload_data!(st) | rerang!(st) | drag_step!(st)

"""
    browse(items, title, unread)

Open the browser under a controller that owns stdin for the whole run.
"""
function browse(items::Vector{Item}, title::AbstractString; behind = nothing)
    isempty(items) && (println("\n  nothing in ", title, "\n"); return 0)
    st = BState(collect(items), String(title)::String)
    restore_view!(st)
    ctrl = Controller()
    st.wake = ctrl
    watch_data!(st)
    watch_sessions!(st)
    # What runs behind the first frame - the launch's refresh (`refresh_all!`) -
    # given `st` once it has its wake. Started, never waited on: the frame
    # is drawn from the list as built, whether the task has had a turn yet
    # or not, and what it brings is a reload.
    behind === nothing || behind(st)
    try
        run!(ctrl, st)
    finally
        # However it ended - `q`, or the terminal going away under it.
        save_view(st)
        # And the pipe's session with it, which would otherwise end
        # only when its client noticed this process gone.
        mux_pipe_close()
    end
end

"""The url the cursor is on, or `""` - which is also what the import row is."""
curl(st::BState) = (isempty(st.items) || st.sel == 0) ? "" : st.items[st.sel].url

"""
    handle!(st, k, ctrl) -> Symbol

One keystroke, with the one question that has to be asked between keys: whether
a draft review has just been walked away from. It goes here rather than in the
dozen places that can move the cursor - `j`, a click, a search jump, going to an
item from the worktree list - because the condition is not "which key was
pressed", it is "the selection changed and something was left behind".

`q` asks whether it meant it, and asks about a draft in the same breath rather
than in a question of its own. The answer comes back through the view, so this
returns `:ok` and the quitting is done there; the controller redraws after every
key.
"""
function handle!(st::BState, k::Int, ctrl::Controller, at::DateTime = utcnow())
    before = curl(st)
    # What the last key said lasts until the next one, and no longer: nothing
    # but a key writes here, so nothing else is left to clear it. A load that
    # lands says so on the pane's border (`pane_stamp`), not here.
    st.status = ""
    # A git that refuses is an answer, not a fault: the status row says what
    # it said, where the controller's catch would have logged a stack trace
    # and left the footer's standing warning over a checkout that is merely
    # wrong. Every key that runs git goes through here, so one catch covers
    # the ones that did not think to.
    r = try
        handle_key!(st, k, ctrl, at)
    catch e
        e isa GitError || rethrow()
        st.status = string("git: ", oneline(e.msg))
        :ok
    end
    # Here and not in each key: whatever the key did to the cursor, the pane
    # follows it. The controller does the same after every event, which is
    # what reaches a cursor moved from a dialog; this is the key's own, for a
    # caller that is not the controller.
    settle!(st)
    r === :quit && (quit_prompt!(st, ctrl); return :ok)
    if curl(st) != before
        rearm_batch!(st, before)
        batch_prompt!(st, ctrl, curl(st))
    end
    r
end

"""Ask before quitting, because `q` ends the whole program from one key press.

Nothing written is lost - notes, snoozes, the archive and the done marks all go
to disk as they are made, and a draft review lives on GitHub. What a stray `q`
costs is the session it was typed into: the fetch that filled the list, where
you were in it, and the panes on the screen. That is small enough that a modal
would be an imposition every time and large enough to be worth one key.

The confirming key is deliberately not `q` again, which a doubled keystroke
answers on its own, and not `↵`, which is the reflex a dialog appearing
produces.

This is the *only* question `q` asks. A draft review is the one other thing that
wants saying before the program goes away, so it says it here, in a row of this
box and as the `A` that submits it everywhere else - not as a second dialog in
front of this one. That is what it used to be, and it could not be got past:
dismissing it left the draft exactly as it was, so the next `q` asked again and
quitting was unreachable while a draft was held.

Both facts are gathered rather than assumed - the sessions counted, the draft
looked up - because "these carry on without you" and "this one does not" are the
two things about leaving worth knowing, and a screen showing either does not say
it.
"""
function quit_prompt!(st::BState, ctrl::Controller)
    n = length(mux_sessions(SESSION_PREFIX))
    a = draft_answer(st, ctrl)
    answers = Pair{String,Any}["yY" => () -> :quit]
    a === nothing || push!(answers, last(a))
    notes = String[]
    a === nothing || push!(notes, first(a))
    n == 0 || push!(notes, string(n, n == 1 ? " session keeps" : " sessions keep",
                                  " running \u00b7 quitting does not end them, and the next wl lists them again"))
    # Only when there was nothing else to say. A box that says a draft is unsent
    # and in the next breath that nothing is left running is contradicting
    # itself over two different meanings of the word.
    isempty(notes) && push!(notes, "nothing here is left running")
    push_view!(ctrl, ConfirmView("Quit", notes, answers;
        hint = a === nothing ? "y quits \u00b7 any other key stays" :
               "y quits and leaves the draft \u00b7 A submits it first \u00b7 any other key stays"))
end

"""Leaving the draft's item again makes it a question again.

The draft is durable and this program is the only thing that keeps mentioning
it, so "leave it" has to mean *not now* rather than *never ask again*. What says
you are still working on it is having gone back to it - so the question is
re-armed by walking off it, and moving between two other items asks nothing.
"""
function rearm_batch!(st::BState, before::AbstractString)
    b = st.batch
    (b === nothing || !get(b, :asked, false) || b.url != before) && return false
    st.batch = mkbatch(b.url, b.ref, b.review, b.n)
    true
end

"""A paste is a query while one is being typed, and otherwise nothing: text
pasted into a list is not the keys it happens to spell."""
function onpaste!(st::BState, s::AbstractString, ctrl::Controller)
    if st.typing
        h, w = displaysize(ctrl.term)
        iw = st.diw > 0 ? st.diw : layout(st, w, h).riw
        TermInput.paste!(st.query, s)
        st.search = text(st.query)
        research!(st, iw)
    else
        st.status = "a paste is text and not keys, and none it spelled were pressed \u2014 / to search with it"
    end
    :ok
end

# Context expansion and the editor both need a local checkout. Ask for it the
# first time it is actually needed, rather than as up-front configuration.
#
# What is typed is kept for good - one path per repository, for every item
# of it from then on - so the prompt says so, and says where. And a path
# whose remotes do not name the repository is asked about once more before
# it is kept: forks and mirrors are legitimate, but so is a slip, and one
# checkout pinned for two unrelated repositories (2026-09-23) was every
# worktree of it listed twice, with a warning after the fact nobody read.
# The same path entered again is the answer.
function needs_repo!(st::BState, ctrl::Controller, it::Item, action;
                     seed = "", note = "", anyway = "")
    push_view!(ctrl, PromptView(
        "Local checkout for $(it.repo)",
        isempty(note) ?
            string("Path to a clone or worktree of ", it.repo, ". Recorded in ",
                   contractuser(localfile()), " as this repository's checkout, for ",
                   "every item of it from now on. Any worktree of it will do.") : note,
        p -> begin
            full = abspath(expanduser(String(p)))
            rs = try remote_names(full) catch; nothing end
            if rs !== nothing && full != anyway &&
               !any(r -> lowercase(r) == lowercase(it.repo), rs)
                needs_repo!(st, ctrl, it, action; seed = p, anyway = full,
                            note = string(full, " is not ", it.repo, ": ",
                                          isempty(rs) ? "it has no GitHub remote" :
                                          string("its remotes are ", join(rs, ", ")),
                                          ". Enter again to pin it anyway."))
                return
            end
            try
                rp = register_repo!(it.repo, p)
                st.status = string("pinned ", it.repo, " -> ", rp.path,
                                   rp.matched ? "" : "  (remote does not match)")
                action()
            catch e
                st.status = "could not pin: " * first(sprint(showerror, e), 80)
            end
        end; initial = seed))
end

function handle_key!(st::BState, k::Int, ctrl::Controller, at::DateTime = utcnow())
    h, w = displaysize(ctrl.term)
    L = layout(st, w, h)
    # From the last frame, not from `layout`: those agree in the browser and do
    # not when a hosted pane has taken half the screen. `lpage` is the item
    # list's and stays `layout`'s, since the list is not drawn beside a pane.
    iw = st.diw > 0 ? st.diw : L.riw
    page = st.dpage > 0 ? st.dpage : L.page
    lpage = L.lpage
    # While the query is being typed it takes every key, so that `/julia` is a
    # search and not four commands. Enter keeps it, escape drops it, and `↑` in
    # the detail pane brings back the last one; the rest is `LineInput`'s, so it
    # edits the way every other field does.
    if st.typing
        if k in (13, 10)
            commit_search!(st, iw)
        elseif k == 27
            st.search = ""; st.typing = false
            st.searchin === :list && refilter!(st)
        elseif k == K_UP && st.searchin === :detail
            settext!(st.query.buf, st.lastsearch)
            st.search = st.lastsearch; research!(st, iw)
        elseif TermInput.handle!(st.query, k) === :ok && text(st.query) != st.search
            st.search = text(st.query); research!(st, iw)
        end
        return :ok
    end
    # The shifted arrows extend the selection, and the detail pane is the only
    # thing here that has one. In the two lists they are the arrows they are
    # drawn on rather than keys that do nothing, and every other modifier on a
    # named key is the key alone everywhere. After the query, which has the
    # key as it came: Alt-Left is a word there, as in every field.
    k in (K_SHIFT | K_UP, K_SHIFT | K_DOWN) && st.focus === :detail && st.lmode !== :filters ||
        (k = unmodified(k))
    if k == Int('/')
        st.typing = true
        st.search = ""
        settext!(st.query.buf, "")
        st.searchin = st.focus === :detail ? :detail : :list
        st.hidden = 0
        st.searchin === :list && refilter!(st)
        return :ok
    elseif k == Int('q')
        return :quit          # Escape no longer quits: it heads key sequences
    elseif k == Int('\t') || k == K_SHIFT | 9
        st.focus = st.focus === :list ? :detail : :list
    elseif k == Int('f')
        st.lmode = st.lmode === :filters ? :items : :filters
        st.focus = :list
    elseif k == Int('m')
        # Handled up here rather than with the other actions so it still works
        # in the filter pane - a terminal that cannot report the mouse has to be
        # escapable from wherever you happen to be standing.
        st.mouse = mouse!(ctrl, !ctrl.term.mouse)
        clearsel!(st)
        st.status = st.mouse ? "mouse on — drag to select, y to copy" :
                               "mouse off — the terminal's own selection is back"
    elseif k == Int('?')
        # Up here with `m` and for the same reason: the key that says what the
        # keys do has to work from wherever you are standing, the filter pane
        # and the import row included.
        push_view!(ctrl, HelpView())
        return :ok
    elseif k in (10, C_K) && st.lmode === :items && !isempty(st.items)
        # `^j`/`^k` step the item list from wherever the keyboard is, so a
        # thread can be read one after the next without `tab` back and forth.
        # `^j` is a line feed, which a terminal in raw mode sends for nothing
        # but `^j` - `↵` is a carriage return - so it is not `↵` here.
        st.sel = clamp(st.sel + (k == 10 ? 1 : -1), 1, length(st.items))
    elseif st.focus === :list && st.lmode === :filters
        frows = filter_rows(st)
        nf = length(frows)
        # The pager's keys, as the item list has them. The filter list is long
        # enough to need them - it is every lane, every repo and every label
        # seen - and `nf` is its bound the way `length(st.items)` is that list's.
        to = listmove(k, st.frow, nf, lpage)
        if to !== nothing; st.frow = to
        elseif k in (Int('n'), Int('N'))
            g = filter_groups(frows)
            if !isempty(g)
                st.frow = k == Int('n') ?
                          g[something(findfirst(>(st.frow), g), length(g))] :
                          g[something(findlast(<(st.frow), g), 1)]
            end
        elseif k == 13;           toggle_filter!(st, ctrl)
        elseif k == Int('c')
            st.filters = Filters(); refilter!(st; keeprow = false)
        end
    elseif st.focus === :list
        # Zero is the import row, which is why the floor here is not one. `g`
        # stops at the first item rather than on it: the top of the list is
        # where the work is, and the row above the top is asked for by moving
        # up off it.
        to = listmove(k, st.sel, length(st.items), lpage; lo = 0)
        if k in (Int('g'), K_HOME);          st.sel = min(1, length(st.items))
        elseif to !== nothing;               st.sel = to
        elseif k == 13
            # The row that is not an item does the one thing it is for; every
            # other row hands the keys to the pane beside it.
            st.sel == 0 ? import_action(st, ctrl, at) : (st.focus = :detail)
        end
    else
        n = length(rows(st.nodes, iw))
        # Moving the cursor drops the selection. Only those keys rather than
        # every one, so that `y` - which falls through this branch to the
        # actions below - can still see what is selected.
        to = listmove(k, st.nrow, n, page)
        (to !== nothing || k in (Int('n'), Int('N'), 13)) && clearsel!(st)
        if k in (Int('J'), K_SHIFT | K_DOWN, Int('K'), K_SHIFT | K_UP)
            # The keyboard half of a drag: the anchor is wherever the cursor
            # already was, and every press moves the far end of the range. Not
            # in the list above, so these are the four keys in this pane that
            # move the cursor and keep what is selected - which is the whole of
            # what they are for.
            #
            # Two spellings because both are reached for: the arrows are what a
            # selection is extended with everywhere else, and `J`/`K` are what
            # `j`/`k` are already under the hand. They are also the two capitals
            # in the program that change nothing on GitHub, which the rule can
            # afford: a selection is a way of pointing at rows, and `y` and `c`
            # are what act on it.
            st.anchor == 0 && (st.anchor = st.nrow)
            st.nrow = clamp(st.nrow + (k in (Int('J'), K_SHIFT | K_DOWN) ? 1 : -1), 1, n)
            st.sela, st.selb = st.anchor, st.nrow
            st.status = string(abs(st.selb - st.sela) + 1, " rows selected — y to copy")
        elseif to !== nothing;               st.nrow = to
        elseif k == Int('n')
            (isempty(st.search) || st.searchin !== :detail) ? jumpnode(st, 1, iw) :
                                                              jumpmatch(st, 1, iw)
        elseif k == Int('N')
            (isempty(st.search) || st.searchin !== :detail) ? jumpnode(st, -1, iw) :
                                                              jumpmatch(st, -1, iw)
        elseif k == 13
            i = curnode(st, iw)
            # Prose that carries on after a block has no fold of its own, so
            # `↵` inside it folds the comment it is part of, which is the thing
            # the reader is pointing at.
            i > 0 && isbare(st.nodes[i]) && (i = parentnode(st.nodes, i))
            if i > 0
                st.nodes[i].open = !st.nodes[i].open
                st.nrow = headerrow(st, i, iw)
            end
        end
    end
    # Neither of these is about the selected item, so both sit above the guard
    # that wants one - the same reason `z` and `I` do.
    if k == Int('\'') && st.lmode !== :filters
        view_action(st, ctrl)
        return :ok
    elseif k in (Int('`'), Int('~')) && st.lmode !== :filters
        # Back and forward through where the reader has been - the lists and
        # the rows looked at in them, not only the filters (`note_place!`).
        # `~` because it is the shifted `\`` on the keyboards this was written
        # on, which is the pair a way back and a way forward want to be.
        st.status = step_place!(st, k == Int('`') ? -1 : 1)
        return :ok
    end
    # Above the guard as well, and an empty list is exactly when `z` is wanted:
    # archiving or snoozing the last row of a lane empties it, and the way back
    # used to be swallowed along with every per-item key.
    if k == Int('z') && st.lmode !== :filters
        st.status = undo!(st)
        return :ok
    elseif k == Int('Z') && st.lmode !== :filters
        # A capital that reaches nothing but this machine: the shifted `z`,
        # which is where redo is in every program that pairs the two, and a
        # key that can only put back what `z` took is no way to reach GitHub.
        st.status = redo!(st)
        return :ok
    end
    # Above the guard for the same reason `z` is: an empty list is exactly when
    # the dashboard most wants rebuilding, and "nothing is selected" is not an
    # answer to "fetch everything again".
    if k == Int('u') && st.lmode !== :filters
        st.status = refresh_all!(st)
        return :ok
    end
    # For the same reason: `I` is about something that is *not* here yet, so
    # wanting it and having nothing selected are the same situation. A list
    # filtered down to nothing, or a dashboard whose lanes returned nothing, is
    # exactly where the first import gets made. Uppercase because it is a
    # fetch, like `R`; the lowercase letter went to the `"` list.
    if k == Int('I') && st.lmode !== :filters
        import_action(st, ctrl, at)
        return :ok
    end
    # `st.sel == 0` is the import row, which is not an item and answers to none
    # of the keys below.
    if st.lmode === :filters || st.sel == 0 || isempty(st.items)
        return :ok
    end
    it = st.items[clamp(st.sel, 1, length(st.items))]
    # A notice answers the keys that mean something for one here, and refuses
    # the ones that would reach for a thread, a checkout or a mark it has not
    # got; the rest - the readings, `y`, `w` - fall through as for any row.
    isnotice(it) && notice_key!(st, it, k, ctrl) && return :ok

    # Context expansion and the editor both need a local checkout, asked for
    # the first time it is needed: `needs_repo!`.
    #
    # How `t` and `T` report, now and when a question they asked is answered.
    # Made once here rather than in each branch: a variable assigned twice and
    # captured by a closure is boxed.
    say = rr -> report_session!(st, ctrl, rr)

    if k in (Int('['), Int(']')) && st.mode in (:diff, :pushed)
        ni = curnode(st, iw)        # not `i`, which the closure would box
        if ni > 0
            dir = k == Int('[') ? -1 : 1
            retry_expand = () -> begin
                rr = expand_hunk!(st.nodes, ni, it, dir)
                st.status = rr isa String ? rr : ""
            end
            r = expand_hunk!(st.nodes, ni, it, dir)
            r === :needs_repo ? needs_repo!(st, ctrl, it, retry_expand) :
                (st.status = r isa String ? r : "")
        end
        return :ok
    elseif k == Int('o')
        # Open, in VS Code. It was `e` until `e` became done (2026-09-21).
        # On a commit in a list of them, that commit.
        sha = commit_target(st, iw)
        if sha !== nothing
            retry_commit = () -> (rr = open_commit(it, sha; items = st.all);
                                  st.status = rr isa String ? rr : "")
            r = open_commit(it, sha; items = st.all)
            r === :needs_repo ? needs_repo!(st, ctrl, it, retry_commit) :
                                (st.status = r isa String ? r : "")
            return :ok
        end
        # Where in the file, and not `at`, which is the time this key is handled.
        spot = edit_target(st, iw)
        retry_edit = () -> (rr = open_editor(it, spot; mode = st.mode, items = st.all);
                            st.status = rr isa String ? rr : "")
        r = open_editor(it, spot; mode = st.mode, items = st.all)
        r === :needs_repo ? needs_repo!(st, ctrl, it, retry_edit) :
                            (st.status = r isa String ? r : "")
        return :ok
    elseif k == Int('t')
        # `say` and not the return value alone: `t` may have to ask which
        # checkout, or whether to check the branch out there, and the answer
        # to that arrives long after this call has returned. Both routes
        # report through the same line. `st.all` is for the second question:
        # which item's branch a copy has been reused for.
        retry_term = () -> say(open_terminal(it, ctrl, say; items = st.all))
        r = open_terminal(it, ctrl, say; items = st.all)
        r === :needs_repo ? needs_repo!(st, ctrl, it, retry_term) : say(r)
        return :ok
    elseif k == Int('T')
        retry_agent = () -> say(open_agent(it, ctrl, say; items = st.all))
        r = open_agent(it, ctrl, say; items = st.all)
        r === :needs_repo ? needs_repo!(st, ctrl, it, retry_agent) : say(r)
        return :ok
    elseif k == Int('v')
        st.status = edit_note(st, it, ctrl)
        return :ok
    elseif k == Int(';')
        field_action(st, ctrl, it, at)
        return :ok
    elseif k == Int('x')
        st.status = archive!(st, it, at)
    elseif k == Int('w')
        # `w` for *when*: three of the four orders are one. Left where it was
        # when the keys moved to match the inboxes, since neither GitHub's nor
        # Gmail's binds it and the better letters, `s` and `o`, are snooze
        # and open.
        i = findfirst(x -> x[1] === st.sort, SORTS)
        st.sort = SORTS[mod1(something(i, 1) + 1, length(SORTS))][1]
        refilter!(st)
        st.status = string("sorted ", last(SORTS[findfirst(x -> x[1] === st.sort, SORTS)]))
        return :ok
    elseif k == Int('"')
        # Not per-item: a worktree outlives whatever was opened on it, and this
        # is the only place every one of them - and every session in them - can
        # be seen at once.
        # Every item, not the filtered ones: a row should not lose the pull
        # request it belongs to because a filter is hiding it elsewhere.
        push_place!(ctrl, worktree_view(st.all;
                                        source = () -> st.all,
                                        wake = ctrl,
                                        onitem = x -> select_item!(st, x),
                                        # On the row it was left on, which a
                                        # pane opened from it and closed again
                                        # comes back to.
                                        places = st.wtplaces,
                                        onadopt = (repo, br, take) ->
                                            take ? adopt!(st, repo, br, at) :
                                                   unadopt!(st, repo, br, at)))
        return :ok
    end

    # Lowercase shows you something, uppercase changes something. `c` was the
    # composer and `C` the checks pane, which had it exactly backwards.
    # A second `d` or `p`, on what it shows, asks what to show instead: a run
    # of the pull request's commits, or another head to compare from.
    if k == Int('d') && st.mode === :diff; diff_picker(st, ctrl, it)
    elseif k == Int('p') && st.mode === :pushed; pushed_picker(st, ctrl, it)
    elseif k == Int('d');     st.mode = :diff
    # `h` for *history*: the conversation with the pushes, closes and merges
    # in it, which is the one word that picks this out from the three below -
    # they are readings of the item too, so `i` would not have. It was `o`
    # until `o` became open.
    elseif k == Int('h'); st.mode = :comments
    # The fourth reading of an item, and the only one that is about *you*: the
    # other three are what it is, what it changes and whether it builds, and
    # this one is what has happened to it since you were last here.
    elseif k == Int('p'); st.mode = :pushed
    elseif k == Int('c'); st.mode = :checks
    elseif k == Int('y')
        # OSC 52, so the copy works over ssh and through tmux. Also shown in the
        # footer, since OSC 52 is disabled by default in some terminals.
        txt = selection_text(st, iw)
        note = if isempty(txt)
            i = curnode(st, iw)
            txt = i > 0 ? jstr(st.nodes[i].meta, :url, weblink(it)) : weblink(it)
        else
            string(count(==('\n'), txt) + 1, " lines")
        end
        clip(ctrl.term, txt)
        st.status = string("copied ", note)
    elseif k == Int('l')
        i = curnode(st, iw)
        if i > 0 && haskey(st.nodes[i].meta, "bk")
            n = st.nodes[i]
            n.raw = bk_log(n.meta["bk"], n.meta["job"])
            n.cw = -1; n.open = true
            st.status = "log fetched"
        end
    elseif k == Int('C'); compose_action(st, ctrl, it, iw)
    elseif k == Int('A'); review_action(st, ctrl, it)
    elseif k == Int('M'); merge_action(st, ctrl, it)
    elseif k == Int('L'); label_action(st, ctrl, it)
    elseif k == Int('e')
        # Done, the word and the key GitHub's inbox and Gmail use, so the
        # hand that lives there finds it here; it was `r` until 2026-09-21.
        # The other state is *not done*, not *undone*: `z` is undo, and a
        # state named after the verb the next key over performs reads as its
        # result. No "done and next" (`]`) beside it: in the base list this
        # takes the row out, and the cursor is already on the next. A toggle:
        # on something unread it marks it done, on something done it
        # puts it back. `u` used to be the unconditional half of this and is
        # now the whole refresh - two presses of a toggle reach either state,
        # and nothing else in the program could ask for a refresh at all.
        # The stamp is what says which way this toggles - `seen_of`, the one
        # answer to "is it unread" - and it works on anything on screen.
        was = seen_of(it, Marks(st)) === :unread
        seen = was
        # Read up to what was *in front of you*, not up to now: the newest
        # event the thread on screen shows, or the last movement on record if
        # it shows more - an approval with no comment, a merge, a CI edge -
        # whichever is later. A comment that arrived while you were reading,
        # or while you were away from a pane loaded ten minutes ago, is in
        # neither and stays unread. No clock is in it, this machine's or
        # GitHub's: every one of those is a time GitHub wrote on an event.
        # Without a thread on screen it is the movement alone, which is what
        # `s` and `x` write too; see `moved_of`.
        fi = findfirst(n -> haskey(n.meta, "seen_up_to"), st.nodes)
        prev, prevhead = mark_at(it.url, "done"), mark_at(it.url, "done_head")   # raw
        # A snooze that has run out is over once the row is read: it goes
        # with the stamp, or the stamp - the movement, under the wake -
        # would leave the row unread. See `woken_by`.
        woke = seen && woken_by(it.url, st.wakes, at)
        prevsnooze = woke ? get_field(it.url, "snooze") : nothing
        prevlast = woke ? get_field(it.url, "last_snooze") : nothing
        prevtouch = woke ? touched_at(it.url) : nothing
        if seen
            # And the head it stood at, which is the other half of where you
            # were: the stamp says a comment written after it is new, and the
            # sha is what `p` diffs the branch against. Taken off the item
            # rather than asked for - `head_sha` would shell out for the rows
            # the lanes do not cover, on the key loop, to answer a question
            # about a pull request that may not even have moved. A row with no
            # sha records none and has no `p` view, which is what it had before.
            # An adopted branch's is its checkout's tip, which is local.
            upto = something(moved_of(it), stamp(at))
            fi === nothing || (upto = max(upto, jstr(st.nodes[fi].meta, :seen_up_to, "")))
            # And folded: a row said unread by hand whose movement is still
            # under its source's floor goes back to saying nothing, since
            # the floor answers - unless it is filed or still snoozed,
            # which stamp as `x` and `s` do (`held_by`): a snoozed row that
            # moved is unread, and folded, its wake would count from
            # nothing. A woken one is over below. The head is recorded
            # either way.
            held = haskey(st.archived, it.url) || (haskey(st.wakes, it.url) && !woke)
            held || (upto = folded(upto, floor_of(it, st.sources)))
            set_done_mark(it.url, upto, item_head(it); fold = true)
            woke && set_fields(it.url, end_snooze(st.wakes[it.url]), at)
        else
            mark_unread([it.url])
        end
        # And the agent's bell, which is the same kind of thing as the woken
        # snooze: a reason to be unread that the stamp cannot answer.
        rang = seen ? agent_seen!(it.url) : String[]
        push_undo!(st, Undo(string(seen ? "done " : "not done ", it.ref), it.url, () -> begin
            # Raw, and with `fold`: a folded mark is no stamp and a head, and
            # that is what goes back, not the head dropped with the stamp.
            set_done_mark(it.url, prev, prevhead; fold = true)
            # The clock goes back after the snooze: `set_fields` stamps it.
            woke && (set_fields(it.url, ["snooze" => prevsnooze, "last_snooze" => prevlast]);
                     set_touched(it.url, prevtouch))
            agent_ring!(rang)
        end; keys = woke ? ["done", "done_head", "snooze", "last_snooze", "touched"] :
                           ["done", "done_head"],
             redo = () -> (seen && agent_seen!(it.url); nothing)))
        # The list is what the axes say it is, so a row that has just stopped
        # answering one of them leaves - which for `e` in the base list is the
        # whole of reading an inbox.
        refilter!(st)
        st.status = seen ? "done" : "not done"
    elseif k == Int('s')
        snooze_action(st, ctrl, it, at)
    elseif k == Int('R')
        st.status = refresh_item!(st)
    end
    :ok
end
