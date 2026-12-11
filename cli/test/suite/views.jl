# The view stack: what replaces what, what stacks on what, and what may only
# ever be in the air once.

@testset "one fetch in the air per thing being fetched" begin
    # A view holds one `pending`, and the next load overwrites it - so holding
    # `j` down the list started a `gh api graphql` per row and abandoned all but
    # the last: a process each, a rate limit spent on answers nobody reads, and
    # the winner decided by whichever finished last. It is also what stopped
    # package precompilation dead, because nothing held a handle on any of them.
    # Drained first, because the map is the whole process's: testsets above
    # have driven `load_nodes!` and left their fetches in the air, and that is
    # the state this is about.
    W.drain_fetches!()
    @test isempty(W.INFLIGHT)

    started = Ref(0)
    slow(key) = W.fetching(key) do
        started[] += 1
        sleep(0.3)
        key
    end

    # Asking five times for something already in the air joins it.
    ts = [slow("a") for _ in 1:5]
    @test all(t -> t === ts[1], ts)
    @test length(W.INFLIGHT) == 1
    W.drain_fetches!()
    @test isempty(W.INFLIGHT)          # the task takes itself out when it ends
    @test istaskdone(ts[1]) && fetch(ts[1]) == "a"
    @test started[] == 1

    # A different key is a different fetch, and once one is done, asking again
    # starts a new one rather than handing back the finished task.
    slow("b"); W.drain_fetches!()
    t3 = slow("a"); W.drain_fetches!()
    @test started[] == 3 && t3 !== ts[1]

    # A failure is logged rather than swallowed - an abandoned task's value is
    # never fetched, so this is the last place it could be noticed at all - and
    # it does not wedge the map.
    isfile(W.errlog()) && rm(W.errlog())
    bad = W.fetching("boom") do; error("nope"); end
    try; wait(bad); catch; end
    W.drain_fetches!()
    @test isempty(W.INFLIGHT)
    @test isfile(W.errlog()) && occursin("nope", read(W.errlog(), String))
    rm(W.errlog())

    # Draining nothing is not an error, and is what the precompile workload
    # calls when the keys it pressed happened to start nothing.
    @test W.drain_fetches!() === nothing
end

@testset "a diff nobody is waiting for stops being laid out" begin
    # Tasks are cooperative and a fetch is `@async` on the key loop's thread,
    # so a forty-thousand-line diff was three seconds in which no key was read
    # - not even the one that moved off it - and then three seconds of work
    # thrown away. The layout stops for breath now (`checkpoint`), and asks
    # whether anybody still wants it when it does.
    W.drain_fetches!()
    keep = W.BREATH_NS[]
    W.BREATH_NS[] = 0                   # a breath at every checkpoint
    hunk(i) = string("diff --git a/f", i, ".jl b/f", i, ".jl\n@@ -1,2 +1,2 @@\n",
                     "-old_line_number_", i, " = compute(", i, ")\n",
                     "+new_line_number_", i, " = compute(", i, ")\n context\n")
    txt = join(hunk(i) for i in 1:400)
    try
        # Outside a fetch it is nothing at all: the suite, a command, the key
        # loop itself have nobody to give a turn to.
        @test W.checkpoint() === nothing

        # Wanted, it runs to the end - and the key loop has turns throughout.
        turns = Ref(0); going = Ref(true)
        ticker = @async while going[]; turns[] += 1; yield(); end
        t = W.fetching("lay a") do; W.hunk_nodes(txt, "u"); end
        @test length(fetch(t)) == 400
        going[] = false; wait(ticker)
        @test turns[] > 100

        # Unwanted, it stops at its next breath: out of the map in the same
        # breath, so nobody joins it on its way out, and not an error - the
        # log is for failures, and this is a reader moving on.
        isfile(W.errlog()) && rm(W.errlog())
        want = Ref(true)
        laid = Ref(0)
        t = W.fetching("lay b"; wanted = () -> want[]) do
            ns = W.hunk_nodes(txt, "u"); laid[] = length(ns); ns
        end
        yield(); yield()                # under way
        @test haskey(W.INFLIGHT, "lay b")
        want[] = false
        @test_throws TaskFailedException fetch(t)
        @test t.exception isa W.Abandoned && laid[] == 0
        @test !haskey(W.INFLIGHT, "lay b") && !haskey(W.WANTS, "lay b")
        @test !isfile(W.errlog())

        # Two askers: one moving on does not stop it for the other.
        want[] = true
        other = Ref(true)
        t1 = W.fetching("lay c"; wanted = () -> want[]) do; W.hunk_nodes(txt, "u"); end
        t2 = W.fetching("lay c"; wanted = () -> other[]) do; error("not run"); end
        @test t1 === t2
        yield(); want[] = false
        @test length(fetch(t1)) == 400
        @test !haskey(W.WANTS, "lay c")

        # And the browser's question is the pane's own: is it still loading
        # this key. Moving the cursor is what answers no.
        st = mkstate()
        st.loaded = ""; st.nodes = W.Node[]
        key = W.mode_key(st, st.items[st.sel], st.mode)
        W.load_nodes!(st)               # held for the dwell, which starts here
        st.selat -= W.LOAD_AFTER[]
        W.load_nodes!(st)
        @test st.pending !== nothing
        asked() = any(w -> w(), get(W.WANTS, key, Any[]))
        @test asked()
        st.sel = st.sel == 1 ? 2 : 1
        W.load_nodes!(st)
        @test st.pendkey != key && !asked()
    finally
        W.BREATH_NS[] = keep
        W.drain_fetches!()
    end
end

@testset "another window's writes arrive on their own" begin
    # `wl set` in another terminal, a second browser, the refresh on a timer:
    # each writes a file this process is holding a copy of, and the copy used to
    # stand until the browser was restarted.
    st = mkstate()
    it = st.items[st.sel]
    # A write of our own is not news, which is what stops a keystroke that
    # archives from rebuilding the list a moment later.
    W.draft!(it.url)
    @test W.ours(W.localfile())
    @test W.reload_data!(st) === false
    # The same file, changed by somebody else: the mark is theirs, and the lane
    # is membership in the file rather than in what we read at startup.
    delete!(W.OURS, abspath(W.localfile()))
    @test !W.ours(W.localfile())
    st.reload = true
    @test W.reload_data!(st) === true
    @test haskey(st.drafts, it.url)
    W.undraft!(it.url)

    # A refresh landing is the one change that adds and removes rows, so it is
    # the one that rebuilds the list - and the rows the inbox holds that no
    # corpus row covers are rebuilt from the file the way launch built them,
    # rather than carried across by hand off a set the poll wrote once.
    ghost = "https://github.com/o/r/issues/1"
    W.Events.inbox_add!([Dict{String,Any}(
        "url" => ghost, "repo" => "o/r", "number" => 1, "title" => "unread and untracked",
        "is_pr" => false, "state" => "open", "author" => "a",
        "updated" => "2026-09-03T00:00:00Z", "comments" => 0,
        "labels" => String[], "mine" => false)])
    try
        st.factsat, st.reload = 0.0, true
        @test W.reload_data!(st) === true
        @test st.factsat != 0.0
        g = findfirst(x -> x.url == ghost, st.all)
        @test g !== nothing && st.all[g].lane == "activity"
        @test any(x -> x.url == it.url, st.all)
        @test "o/r" in st.repos                 # the axes are rebuilt with the list
    finally
        W.Events.inbox_drop!([ghost])
    end
end

@testset "a file with no items yet keeps the rows on screen" begin
    # A refresh landing in a wiped `fetched.json` writes `inbox` first, from
    # its poll, and `items` last - and on 2026-09-17 the browser read the file
    # between the two, died in `loaditems` and stood the error in the footer
    # over a list it had the whole time.
    st = mkstate()
    n = length(st.all)
    keep = W.FETCHED[]
    isfile(W.errlog()) && rm(W.errlog())
    try
        W.FETCHED[] = joinpath(mktempdir(), "fetched.json")
        W.put_fetched!("inbox", Dict{String,Any}("items" => Dict{String,Any}()))
        delete!(W.OURS, abspath(W.FETCHED[]))
        st.factsat, st.reload = 0.0, true
        @test W.reload_data!(st) === true
        @test length(st.all) == n                # nothing replaced them
        @test !isfile(W.errlog())                # and nothing was wrong
        # A corpus of no rows is a corpus, and does replace them.
        W.put_fetched!("items", Dict{String,Any}())
        st.factsat, st.reload = 0.0, true
        @test W.reload_data!(st) === true
        @test isempty(st.all)
    finally
        W.FETCHED[] = keep
    end
end

@testset "the watch is on the directory, and only wakes for what is read" begin
    # A watch rather than a poll: this directory changes a few times an hour,
    # and polling it would be a wakeup a second for the life of the session.
    d = mktempdir()
    was = W.DATA_DIR[]
    try
        W.DATA_DIR[] = d
        write(joinpath(d, "fetched.json"), "{}")
        st = W.BState(W.Item[], "watched")
        ctrl = W.Controller(); ctrl.running = true
        st.wake = ctrl
        W.watch_data!(st)
        # Not every file in there is on screen: the cache changes on every
        # fetch this program makes, and waking for that would be a wakeup per
        # thread read.
        write(joinpath(d, "errors.log"), "")
        # ...and one that is.
        write(joinpath(d, "local.toml"), "")
        t0 = time()
        while !st.reload && time() - t0 < 10
            sleep(0.1)
        end
        @test st.reload && ctrl.woken
    finally
        W.DATA_DIR[] = was
    end
end

@testset "the keys measure against the width the frame was drawn at" begin
    # Reading a thread beside a hosted pane, `n`/`N` and the highlight landed on
    # the wrong lines. `render` drew the detail at half the screen; `handle_key!`
    # asked `layout` what width it would have had *alone* and indexed rows
    # against that. At 170 columns those are 114 and 74, and the same comment
    # wraps to eight rows or twelve depending which you ask.
    ENV["COLUMNS"], ENV["LINES"] = "170", "40"
    st = mkstate()
    long = repeat("a long sentence that has to wrap several times over ", 6)
    st.nodes = [W.Node("alice  2026-09-01   first", long, :md, true),
                W.Node("bob  2026-09-02   second", long, :md, true)]
    st.metakey = st.items[st.sel].url
    st.focus = :detail                # or the keys below move the list instead
    ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)

    L = W.layout(st, 170, 40)
    lw, _ = W.split_box(170)
    wide, narrow = length(W.rows(st.nodes, L.riw)), length(W.rows(st.nodes, lw - 4))
    @test wide != narrow              # or this test proves nothing

    # Drawn alone, the keys measure against the browser's own width.
    frame(st, 170, 40)
    @test st.diw == L.riw
    W.handle!(st, Int('G'), ctrl)
    @test st.nrow == wide

    # Drawn beside a pane, they measure against what the reader is looking at.
    W.detail_pane(st, st.items[st.sel], lw, 40, true)
    @test st.diw == lw - 4 && st.dpage == 40 - 3
    W.handle!(st, Int('G'), ctrl)
    @test st.nrow == narrow

    # And a page is the pane's height, not the height the detail would have had
    # stacked under a metadata pane.
    st.nrow = 1
    W.detail_pane(st, st.items[st.sel], lw, 40, true)
    W.handle!(st, Int(' '), ctrl)
    @test st.nrow == min(narrow, 1 + (40 - 3))
    pop!(ctrl.stack)
end

@testset "the cursor and the selection survive a change of pane width" begin
    # Select rows, then `C`: the highlight landed on other rows while the
    # composer was up. The comment was right - resolved at the browser's width
    # before the pane moved - but `sela`/`selb` are row indices and the rows
    # beside a composer are wrapped to half the screen, so the same indices
    # named other lines. What was selected is carried across instead.
    ENV["COLUMNS"], ENV["LINES"] = "170", "40"
    st = mkstate()
    long = repeat("a long sentence that has to wrap several times over ", 6)
    st.nodes = [W.Node("alice  2026-09-01   first", long, :md, true),
                W.Node("bob  2026-09-02   second", string(long, "\n\n", long), :md, true)]
    st.metakey = st.items[st.sel].url
    st.focus = :detail
    L = W.layout(st, 170, 40)
    lw, _ = W.split_box(170)
    wide, narrow = W.rows(st.nodes, L.riw), W.rows(st.nodes, lw - 4)
    @test length(wide) != length(narrow)
    # The second paragraph of bob's comment, whole, at the browser's width.
    a = findlast(r -> r.node == 2 && r.part == 0, wide)
    b = length(wide)
    frame(st, 170, 40)
    st.nrow = b; st.anchor = a; st.sela, st.selb = a, b
    before = W.selection_text(st, st.diw)
    @test count(==('\n'), before) == 0 && startswith(before, "a long")
    # Drawn beside the composer, it is the same paragraph on its own rows -
    # the last written line of bob's comment, first row to last - and the
    # cursor is on the line it was on.
    W.detail_pane(st, st.items[st.sel], lw, 40, true)
    @test st.diw == lw - 4
    @test st.sela == findlast(r -> r.node == 2 && r.part == 0, narrow)
    @test st.selb == length(narrow)
    @test st.nrow == st.sela && st.anchor == st.sela
    @test W.selection_text(st, st.diw) == before
    # And back again, once the composer closes.
    frame(st, 170, 40)
    @test st.diw == L.riw && (st.sela, st.selb) == (a, b)
    # A range dragged upwards keeps its ends the way round they were, and the
    # spacer row above a header - part of no written line - stays a row.
    st.sela, st.selb = b, a
    W.detail_pane(st, st.items[st.sel], lw, 40, true)
    @test st.selb == findlast(r -> r.node == 2 && r.part == 0, narrow)
    @test st.sela == length(narrow)
    sp = findfirst(r -> r.node == 2 && r.header && r.part == 1 && isempty(r.src), narrow)
    st.nrow = sp; W.clearsel!(st)
    frame(st, 170, 40)
    @test st.nrow == findfirst(r -> r.node == 2, wide)
    # The same width is no change at all.
    W.rewrap!(st, L.riw, L.riw)
    @test st.nrow == findfirst(r -> r.node == 2, wide)
end

@testset "the mouse beside a composer is measured against the left column" begin
    # A click on the thread beside `C` went nowhere: `SideView` had no mouse
    # handler. And the browser's own measured against `layout`, which is where
    # the detail would have been alone - a column further right, wrapped
    # wider - so beside a pane a click would have landed on some other row.
    ENV["COLUMNS"], ENV["LINES"] = "170", "40"
    st = mkstate()
    long = repeat("a long sentence that has to wrap several times over ", 6)
    st.nodes = [W.Node("alice  2026-09-01   first", long, :md, true),
                W.Node("bob  2026-09-02   second", long, :md, true)]
    st.metakey = st.items[st.sel].url
    st.focus = :detail
    ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
    ed = W.EditorView("Comment on julia#1", "", identity)
    v = W.SideView(ed, st, :inner)
    frame(v, 170, 40)
    lw, _ = W.split_box(170)
    @test st.diw == lw - 4
    B = W.beside_layout(lw, 40)
    narrow = W.rows(st.nodes, B.riw)
    hdr2 = findfirst(r -> r.node == 2 && r.header && r.part == 0, narrow)
    # A press on bob's header row, at the left column's geometry: the cursor
    # lands on it - and nowhere near where `layout` would have put the row.
    press(x, y) = W.onmouse!(v, W.MouseEvent(:press, 0, x, y, 0), ctrl)
    st.ntop = 1
    press(B.rx + 10, B.ry + st.hdr + hdr2)
    @test st.nrow == hdr2
    @test hdr2 != findfirst(r -> r.node == 2 && r.header && r.part == 0,
                            W.rows(st.nodes, W.layout(st, 170, 40).riw))
    # Column 1-2 of it is the fold marker.
    press(B.rx + 2, B.ry + st.hdr + hdr2)
    @test !st.nodes[2].open
    press(B.rx + 2, B.ry + st.hdr + hdr2)
    @test st.nodes[2].open
    # The keys stay with the composer.
    @test v.focus === :inner
    # A drag over the last two rows selects them, at this width.
    frame(v, 170, 40)
    n = length(narrow)
    top = st.ntop
    W.onmouse!(v, W.MouseEvent(:press, 0, B.rx + 10, B.ry + (n - 1 + st.hdr - top + 1), 0), ctrl)
    W.onmouse!(v, W.MouseEvent(:drag, 0, B.rx + 10, B.ry + (n + st.hdr - top + 1), 0), ctrl)
    @test W.selrange(st) == (n - 1, n)
    # Past the column is the composer's side, and the browser never sees it.
    before = (st.nrow, W.selrange(st))
    W.onmouse!(v, W.MouseEvent(:press, 0, lw + 5, 5, 0), ctrl)
    @test (st.nrow, W.selrange(st)) == before
    # Beside a hosted pane on the reading side, the same forwarding.
    pv = W.PaneView(W.IFrame("n", "sh"), st, :read)
    frame(pv, 170, 40)
    W.clearsel!(st)
    W.onmouse!(pv, W.MouseEvent(:press, 0, B.rx + 10, B.ry + st.hdr + hdr2 - st.ntop + 1, 0), ctrl)
    @test st.nrow == hdr2
    pop!(ctrl.stack)
end

@testset "a place replaces a place; a dialog stacks on one" begin
    # `t` from `"` used to leave four views between the shell and the dashboard,
    # so getting back out was ^]tab, esc, esc, ^]tab, esc. Two terminals - or a
    # terminal on top of the worktree list - is not a state anybody meant to be
    # in: a place is somewhere you work, and going somewhere means leaving where
    # you were. A dialog is the exception, because answering a question is the
    # one thing that does return to what asked.
    @test W.isdialog(W.PromptView("t", "", identity)) === true
    @test W.isdialog(W.ChooseView("t", "", Tuple{String,Any}[], identity)) === true

    st = mkstate()
    ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
    v = W.worktree_view(W.Item[])
    @test W.isdialog(v) === false
    W.push_place!(ctrl, v)
    @test length(ctrl.stack) == 2
    # A second place takes the first one's slot rather than covering it.
    W.push_place!(ctrl, W.worktree_view(W.Item[]))
    @test length(ctrl.stack) == 2 && last(ctrl.stack) !== v
    # A dialog over a place keeps the place, which is what makes it a dialog.
    W.push_view!(ctrl, W.PromptView("t", "", identity))
    @test length(ctrl.stack) == 3
    # ...and a place opened from under a dialog still only replaces places.
    W.push_place!(ctrl, W.worktree_view(W.Item[]))
    @test length(ctrl.stack) == 4
    # The root is never a place: it is what every place is somewhere from.
    while length(ctrl.stack) > 1; pop!(ctrl.stack); end
    W.push_place!(ctrl, W.worktree_view(W.Item[]))
    @test length(ctrl.stack) == 2 && first(ctrl.stack) === st

    if W.mux_bin() === nothing
        @info "no tmux; skipping the pane-replaces-pane test"
    else
        n = "wl-test-place"
        W.mux_kill(n)
        W.mux_start(n, pwd(), "sleep 120")
        pv = W.pane_view(n, "sh", ctrl)
        @test W.isdialog(pv) === false
        W.push_place!(ctrl, pv)
        @test length(ctrl.stack) == 2       # took the worktree list's slot
        # Escape after the prefix leaves, the same as `q`: a key that means
        # "out of here" everywhere else should not be the one the prefix has no
        # answer for.
        @test W.onraw!(pv, [W.IFRAME_PREFIX, 0x1b], ctrl) === :pop
        @test W.mux_alive(n) === true       # left running, not killed
        W.mux_kill(n)
        pop!(ctrl.stack)
    end
end

@testset "q asks whether it meant it" begin
    # One key, no modifier, and what it ends is the whole program - the fetch
    # that filled the list, where you were in it, and any pane on the screen.
    st = mkstate()
    ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
    @test W.handle!(st, Int('q'), ctrl) === :ok
    v = last(ctrl.stack)
    @test v isa W.ConfirmView && v.title == "Quit"
    # It is a dialog: the browser underneath is still there to go back to.
    @test W.isdialog(v) === true && length(ctrl.stack) == 2
    # Everything except `y` is no - including `q` again, which a doubled
    # keystroke would otherwise answer, and the enter a picker would have taken.
    for k in (Int('q'), 13, 10, 27, Int('n'), Int('j'))
        @test W.handle!(v, k, ctrl) === :pop
    end
    @test W.handle!(v, Int('y'), ctrl) === :quit
    @test W.handle!(v, Int('Y'), ctrl) === :quit
    # An arrow is not a printable key and must not be read as one.
    @test W.handle!(v, W.K_DOWN, ctrl) === :pop
    # And the key is named on the screen, since a dialog nobody can answer is
    # worse than no dialog.
    fr = unstyled(frame(v, 80, 24))
    @test occursin("Quit", fr) && occursin("y quits", fr)
    @test count(==('\n'), fr) == 23        # a whole frame, like every other view
    pop!(ctrl.stack)
end

@testset "one view on one session, however you get to it" begin
    # `^]t` and `^]T` reach `enter_session` from inside a pane, which is how a
    # shell gets to the agent on the same item and back. The press that names
    # the kind already showing must not open a second view onto one session and
    # leave two `^]q`s between there and the browser.
    if W.mux_bin() === nothing
        @info "no tmux; skipping the one-view-per-session test"
    else
        st = mkstate()
        ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
        wt = mktempdir()
        out = W.enter_session(wt, "master", "a#1", "1", "https://example.com/a/1", "a#1", ctrl, :shell,
                              (_, _) -> "sleep 120")
        @test occursin("started", out)
        @test last(ctrl.stack) isa W.PaneView
        depth = length(ctrl.stack)

        # The same kind again, from the pane it is already showing in.
        out2 = W.enter_session(wt, "master", "a#1", "1", "https://example.com/a/1", "a#1", ctrl, :shell,
                               (_, _) -> "sleep 120")
        @test occursin("already in", out2)
        @test length(ctrl.stack) == depth

        # The other kind is a different session, so it opens - but as a place
        # rather than on top: two terminals on the stack at once is not a state
        # anybody meant to be in, and it is how `t` from `"` left four views
        # between the shell and the dashboard.
        # An agent is asked what to do first, and the answer is what opens it.
        out3 = W.enter_session(wt, "master", "a#1", "1", "https://example.com/a/1", "a#1", ctrl, :agent,
                               (_, _) -> "sleep 120")
        @test out3 == "" && last(ctrl.stack) isa W.AgentPromptView
        ask = last(ctrl.stack)
        ask.agents = [W.Agent("sleeper", "", "sleep 120", "")]
        @test W.handle!(ask, 13, ctrl) === :pop
        @test length(ctrl.stack) == depth
        @test last(ctrl.stack) isa W.PaneView
        @test occursin("started", last(ctrl.stack).child.status)
        @test !any(x -> x isa W.AgentPromptView, ctrl.stack)

        for r in W.session_list()
            r.worktree == wt && W.mux_kill(r.name)
        end
        while length(ctrl.stack) > 1
            W.closeview!(pop!(ctrl.stack))
        end
    end
end

@testset "R re-reads the item on screen" begin
    # Everything else here decides for itself when to re-read, and each of those
    # windows is a guess about how fast the thing changes. `R` is for when the
    # guess is wrong - you pushed a moment ago, and what is wanted is the answer
    # GitHub has now.
    ENV["COLUMNS"], ENV["LINES"] = "150", "40"
    st = mkstate()
    ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
    it = st.items[st.sel]
    # The metadata is asked for again by clearing the key that decides whether
    # it needs asking for, and this starts it rather than leaving it to the
    # `load_meta!` in `settle!`. The cursor has been on the item
    # a while - past the dwell that holds a load of an uncached item.
    st.selurl = it.url; st.selat = 0.0
    W.load_meta!(st)
    @test st.metakey == it.url
    # Said on the borders, not in the status, where it outstayed the read.
    @test W.refresh_item!(st) == ""
    @test st.metakey == it.url && st.metapending !== nothing
    # It is in the footer, because a key nobody can find is a key nobody uses.
    @test occursin("R reload", unstyled(frame(st, 150, 40)))
    # Nothing selected is not a failure, it is nothing to do.
    st.sel = 0
    @test occursin("nothing selected", W.refresh_item!(st))
end

@testset "u rebuilds the whole dashboard" begin
    # `R` is the item under the cursor; `u` is everything - the fetch that used
    # to mean leaving the browser, or running `wl refresh` in another terminal
    # and waiting for the watcher to notice. It took the key `u` had, which was
    # the unconditional half of the read toggle: two presses of `e` reach either
    # state, and nothing at all could ask for a refresh.
    #
    # The refresh itself is a subprocess and is not started here - a testset
    # that spends half a minute against GitHub is not one anybody would run -
    # so what is checked is everything around it.
    ENV["COLUMNS"], ENV["LINES"] = "150", "40"
    st = mkstate()
    @test occursin("u update all", unstyled(frame(st, 150, 40)))

    # A second `u` joins the one in flight instead of starting a second refresh
    # against the same files.
    c = Channel{Nothing}(1)
    t = @async take!(c)
    lock(W.INFLIGHT_LOCK) do; W.INFLIGHT["refresh"] = t; end
    try
        @test W.refresh_all!(st) == "already refreshing"
        # And the title bar says so, top right, while it runs.
        @test W.refreshing()
        top = first(split(unstyled(frame(st, 150, 40)), "\n"))
        @test endswith(top, "refreshing … ") && length(top) == 150
    finally
        put!(c, nothing); wait(t)
        lock(W.INFLIGHT_LOCK) do; delete!(W.INFLIGHT, "refresh"); end
    end
    @test !W.refreshing()

    # With the lock held by another window - here, by this process, which the
    # pid file cannot tell apart - `u` does not refresh over that window's
    # write, and says whose the refresh is.
    st.wake = W.Controller()
    st.reload = false; st.refreshsaid = ""
    held = W.FileWatching.Pidfile.mkpidlock(W.refreshlock())
    try
        @test W.refresh_all!(st) == "refreshing \u2026"; W.drain_fetches!()
        @test st.reload && startswith(st.refreshsaid, "another wl is refreshing")
    finally
        close(held)
    end
    st.reload = false; st.refreshsaid = ""
    # Otherwise the last refresh: when the corpus was fetched, absolute and
    # relative like every other stamp, at the same end of the bar - a standing
    # fact about the whole list, where the status row is one line the next
    # key replaces. With the title still in front of it.
    st.refreshed = "2026-09-18T13:56:13.000000+00:00"
    at = W.ts("2026-09-18T16:00:00Z")
    top = first(split(unstyled(ansi(W.render_frame(st, 150, 40, at))), "\n"))
    @test endswith(top, "refreshed 2026-09-18 13:56  2h ago ")
    @test startswith(top, string(" ", st.items[st.sel].ref))
    # Nothing to say for a corpus never stamped - and not at the title's
    # expense on a narrow screen.
    st.refreshed = ""
    top = first(split(unstyled(ansi(W.render_frame(st, 150, 40, at))), "\n"))
    @test !occursin("refreshed", top)
    st.refreshed = "2026-09-18T13:56:13.000000+00:00"
    top = first(split(unstyled(ansi(W.render_frame(st, 60, 40, at))), "\n"))
    @test !occursin("refreshed", top) && startswith(top, string(" ", st.items[st.sel].ref))
    # It is read off the file with the rows: at launch, and when a refresh
    # lands under the browser.
    d = mktempdir()
    was = W.FETCHED[]
    W.FETCHED[] = joinpath(d, "fetched.json")
    try
        W.save_fetched(Dict("fetched_at" => "2026-09-18T15:00:00.000000+00:00",
                            "items" => Dict{String,Any}()))
        st2 = W.BState(W.Item[], "t")
        @test st2.refreshed == "2026-09-18T15:00:00.000000+00:00"
        W.save_fetched(Dict("fetched_at" => "2026-09-18T15:30:00.000000+00:00",
                            "items" => Dict{String,Any}()))
        st2.factsat = 0.0; st2.reload = true
        @test W.reload_data!(st2)
        @test st2.refreshed == "2026-09-18T15:30:00.000000+00:00"
    finally
        W.FETCHED[] = was
    end

    # The refresh runs in this process, on a task, and reports to
    # `refresh.log`: the file holds everything it said, the status row gets
    # the summary and the warning count off the report itself - no child, no
    # last line read back - and where the rest is. Driven here with the
    # network faked and the data redirected, the way the refresh suite does.
    keeplog, keepi, keepm = W.REFRESHLOG[], W.FETCHED[], W.LOCAL[]
    d = mktempdir()
    W.REFRESHLOG[] = joinpath(d, "refresh.log")
    cp(joinpath("/home/vtjnash/git-worklog/cli/test", "fixture.json"), joinpath(d, "fetched.json"))
    W.FETCHED[] = joinpath(d, "fetched.json")
    W.LOCAL[] = joinpath(d, "local.toml"); write(W.LOCAL[], "")
    try
        quiet = (search = q -> (Any[], 4, 0), fetch_url_map = x -> W.OrderedDict{String,Any}(),
                 poll = (a...) -> Any[], open_list = (a...; kw...) -> [])
        said = W.run_refresh!(W.DateTime(2026, 9, 17); quiet...)
        @test occursin(r"^\d+ items, \d+ changes, \d+ rate-limit points · wl log$", said)
        log = read(W.REFRESHLOG[], String)
        @test occursin("mine", log) && occursin("rate-limit points", log)
        # A lane the refresh has something to say about is a warning, counted
        # on the row; and the file is overwritten per run, not appended.
        said2 = W.run_refresh!(W.DateTime(2026, 9, 17); merge(quiet, (poll = (a...) -> (println(W.warning(), "    x FAILED: no"); Any[]),))...)
        @test occursin(r"points · 1 warning · wl log$", said2)
        @test count("rate-limit points", read(W.REFRESHLOG[], String)) == 1
        # A refresh that throws throws here, with its own cause.
        err = try; W.run_refresh!(W.DateTime(2026, 9, 17); merge(quiet, (poll = (a...) -> error("the poll fell over"),))...); nothing
              catch e; sprint(showerror, e) end
        @test err !== nothing && occursin("the poll fell over", err)
        @test W.refreshlog_name() == W.REFRESHLOG[]
        # And what a launch runs behind its first frame, as `u` does: it lands
        # as a reload that says what the refresh did, and moves the title
        # bar's stamp - which the poll a launch ran until 2026-12-05 did not,
        # so the bar said `refreshing …` and then the old stamp again.
        st3 = W.BState(W.Item[], "t"); st3.wake = W.Controller()
        st3.refreshed = ""; st3.factsat = 0.0
        @test W.refresh_all!(st3, W.DateTime(2026, 9, 18); quiet...) == "refreshing \u2026"
        W.drain_fetches!()
        @test st3.reload && occursin("rate-limit points", st3.refreshsaid) && !W.refreshing()
        W.reload_data!(st3)
        @test startswith(st3.refreshed, "2026-09-18T00:00")
    finally
        W.REFRESHLOG[], W.FETCHED[], W.LOCAL[] = keeplog, keepi, keepm
    end
    @test W.refreshlog_name() == joinpath("data", "refresh.log") || !startswith(W.refreshlog(), W.ROOT)

    # And what it reported is what the reload says. A write from anywhere else
    # still says whose it was, which is the whole point of that line.
    st.refreshsaid = "2135 items, 3 changes, 4200 rate-limit points"
    st.reload = true
    @test W.reload_data!(st)
    @test st.status == "2135 items, 3 changes, 4200 rate-limit points"
    @test isempty(st.refreshsaid)
    st.reload = true
    @test W.reload_data!(st)
    @test occursin("something else wrote", st.status)
end

@testset "raw input pass-through" begin
    # `readraw` is a pure function of a byte stream, like `readevent`.
    @test W.readraw(IOBuffer("j")).bytes == UInt8['j']
    # A sequence must reach the child whole and in order: one blocking byte,
    # then whatever else had already arrived.
    @test W.readraw(IOBuffer("\e[A")).bytes == UInt8['\e', '[', 'A']
    @test W.readraw(IOBuffer("\e[<0;40;12M")).bytes == collect(codeunits("\e[<0;40;12M"))
    @test W.readraw(IOBuffer("pasted text")).bytes == collect(codeunits("pasted text"))
    # A report cut across two reads is read whole, whenever the rest arrives,
    # and none of it reaches the child; what cannot become one goes on.
    for (head, tail) in (("a\e]11;rgb:1e1e", "/1e1e/1e1e\e\\b"), ("a\e]11;#000000\e", "\\b"),
                         ("a\e[?99", "7;1nb"))
        io = Base.BufferStream()
        write(io, head)
        t = @async W.readraw(io)
        sleep(0.1)
        @test !istaskdone(t)
        write(io, tail)
        ev = fetch(t)
        @test ev isa W.SchemeEvent && String(copy(ev.rest)) == "ab"
    end
    io = Base.BufferStream()
    write(io, "\e]x")
    @test W.readraw(io).bytes == collect(codeunits("\e]x"))
    @test W.readraw(IOBuffer("\e")).bytes == UInt8['\e']
    @test W.readraw(IOBuffer("\e[")).bytes == collect(codeunits("\e["))

    # Only a view that asks gets bytes; everything else still gets characters.
    @test W.wantsraw(W.PromptView("t", "", _ -> nothing)) === false

    if W.mux_bin() === nothing
        @info "no tmux; skipping the raw forwarding test"
    else
        n = "wl-test-raw-1"
        W.mux_kill(n)
        tmp = joinpath(mktempdir(), "edit-me.txt")
        write(tmp, "first line\n")
        W.mux_start(n, dirname(tmp), "vi $tmp")
        ctrl = W.Controller(); ctrl.running = true
        v = W.pane_view(n, "vi", ctrl)
        @test v !== nothing
        @test W.wantsraw(v) === true
        sleep(1.5)

        # Bytes as typed, and nothing here knows what any of them mean: `G`,
        # `o`, text, a literal escape and `:wq` drive an editor this code has
        # no model of.
        for s in ("G", "o", "typed through the pane", "\e", ":wq\r")
            @test W.onraw!(v, collect(codeunits(s)), ctrl) === :ok
            sleep(0.5)
        end
        sleep(1.0)
        @test read(tmp, String) == "first line\ntyped through the pane\n"
        # vi quit, and its pane is kept until it has been seen: the sync
        # finds it, and leaving the view is what ends the session.
        @test W.mux_alive(n) === true
        W.pane_sync!(v, ctrl)
        @test v.child.client !== nothing && v.child.exited == 0
        @test W.wantsraw(v) === true              # the pane is kept, to scroll
        @test W.handle!(v, Int('q'), ctrl) === :pop
        @test W.mux_alive(n) === false

        # Ctrl-] is a prefix, not an escape: with every other key forwarded it
        # is the only way left to reach anything this view can do.
        n2 = "wl-test-raw-2"
        W.mux_kill(n2)
        W.mux_start(n2, pwd(), "sh -c 'sleep 120'")
        v2 = W.pane_view(n2, "sh", ctrl)

        # Alone it commits to nothing and waits for its key, which may arrive
        # in the same read or the next one.
        @test W.onraw!(v2, UInt8[W.IFRAME_PREFIX], ctrl) === :ok
        @test v2.child.pending === true
        @test W.onraw!(v2, UInt8[UInt8('r')], ctrl) === :ok     # reread
        @test v2.child.pending === false

        # Doubled, it is a literal Ctrl-] for the child, and the pane stays.
        @test W.onraw!(v2, [W.IFRAME_PREFIX, W.IFRAME_PREFIX], ctrl) === :ok

        # A prefix inside a burst still only takes the byte after it; what came
        # before is the child's and is sent first.
        @test W.onraw!(v2, UInt8[0x61, W.IFRAME_PREFIX, UInt8('r'), 0x62], ctrl) === :ok
        sleep(0.4)
        @test occursin("ab", join(TermIFrame.mux_capture(v2.child.client; escapes = false)))

        # With no browser underneath there is nowhere to pass a key on to, so
        # an unknown one after the prefix says what the prefix takes instead.
        @test v2.beside === nothing
        W.onraw!(v2, [W.IFRAME_PREFIX, UInt8('Z')], ctrl)
        @test occursin("kill", v2.child.status)
        # And `^]?` asks for that list wherever it is pressed.
        v2.child.status = ""
        W.onraw!(v2, [W.IFRAME_PREFIX, UInt8('?')], ctrl)
        @test occursin("full screen", v2.child.status)

        # tab leaves it running; the browser already uses tab to change pane.
        @test W.onraw!(v2, [W.IFRAME_PREFIX, UInt8('\t')], ctrl) === :pop
        @test W.mux_alive(n2) === true             # left running, not killed

        # K is the one that ends it.
        v3 = W.pane_view(n2, "sh", ctrl)
        @test W.onraw!(v3, [W.IFRAME_PREFIX, UInt8('K')], ctrl) === :pop
        @test W.mux_alive(n2) === false
    end
end

@testset "an agent in a session" begin
    # A shell and an agent in one worktree are two different things, so they
    # are two slots, distinguished by kind rather than by anything in the name.
    @test W.mux_name(W.SESSION_PREFIX, "julia", "master", "62841"; kind = :agent) == "wl-julia-master-62841-agent"

    st = W.BState(W.loaditems(), "worklog")
    ctrl = W.Controller(); ctrl.running = true
    it = st.items[1]

    # An agent needs nothing set up. An unregistered repo is the only thing that
    # stops it - where there is a tmux to start one in at all. Guarded like
    # every other session test in this file, and for a stronger reason than
    # theirs: a testset that *fails* here takes the whole run down with it, and
    # every file included after this one silently stops being run. That is how
    # the adoption testset hid behind `archive.jl` for several sessions.
    if W.mux_bin() === nothing
        @info "no tmux; skipping the unregistered-repo guard test"
        @test W.open_agent(it, ctrl) == W.no_mux()
    else
        @test W.open_agent(it, ctrl) === :needs_repo
    end

    # The metadata pane reports a session from the cached list, never by asking
    # for one per frame: `render` is pure and listing them costs a process.
    tasked = it
    if W.mux_bin() !== nothing
        # Two items in one checkout share one session, whichever kind: the
        # second renames and re-tags what is there rather than starting a
        # second one beside it. An agent is a place too - it can be cleared and
        # pointed somewhere else exactly as a shell can be `cd`-ed.
        for kind in (:shell, :agent)
            wt = mktempdir()
            n1 = W.mux_name(W.SESSION_PREFIX, wt, "main", "1"; kind = kind)
            W.mux_start(n1, wt, "sleep 120")
            W.mux_tag!(n1; worktree = wt, kind = kind, item = "a#1")
            @test W.mux_find(wt, kind).item == "a#1"
            n2 = W.mux_name(W.SESSION_PREFIX, wt, "main", "2"; kind = kind)
            W.mux_rename(W.mux_find(wt, kind).name, n2)
            W.mux_tag!(n2; worktree = wt, kind = kind, item = "b#2")
            @test count(r -> r.worktree == wt, W.session_list()) == 1
            @test W.mux_find(wt, kind).item == "b#2"
            @test W.mux_find(wt, kind).name == n2
            W.mux_kill(n2)
        end
    end

    # A tag comes back from tmux as the string it was set with, so that is what
    # a row carries and what the pane reads.
    row(kind, ref; bell = false, dead = false, title = "") =
        W.Session("wl-x", "\$1", "sh", false, bell, dead, "/tmp/x", String(kind), ref, "", "",
                  title)
    st.sessions = W.Session[]
    @test !occursin("running", join(W.meta_lines(st, tasked, 40), "\n"))
    # Matched on the item the session was tagged with, so the pane never has to
    # work out which worktree the item would land in.
    st.sessions = [row(:agent, tasked.ref)]
    lines = join(W.meta_lines(st, tasked, 40), "\n")
    @test occursin("running", lines) && occursin("agent", lines)
    @test !occursin("waiting on you", lines)
    # An agent that rang with nobody attached - its turn ended, or it asked -
    # is waiting, and says so until `T` looks and tmux drops the bell.
    st.sessions = [row(:agent, tasked.ref; bell = true)]
    @test occursin("waiting on you", join(W.meta_lines(st, tasked, 40), "\n"))
    st.sessions = [row(:shell, tasked.ref)]
    @test occursin("shell", join(W.meta_lines(st, tasked, 40), "\n"))
    # One whose child has gone is kept, pane and all, and says so - shell or
    # agent, and it is not an agent waiting: nothing runs in it.
    st.sessions = [row(:agent, tasked.ref; dead = true, title = "\u2733 Count to forty"),
                   row(:shell, tasked.ref; dead = true)]
    lines = unstyled(join(W.meta_lines(st, tasked, 60), "\n"))
    @test occursin("agent  exited · \u2733 Count to forty", lines)
    @test occursin("shell  exited", lines) && !occursin("waiting on you", lines)
    st.sessions = [row(:shell, "someone/else#1")]
    @test !occursin("running", join(W.meta_lines(st, tasked, 40), "\n"))
    # The pane's title where the child set one: an agent's topic, and an
    # agent with no conversation yet is `/cleared`. A shell's is its own words,
    # `/cleared` or not being an agent's to be.
    st.sessions = [row(:agent, tasked.ref; title = "\u2733 Count to forty")]
    lines = unstyled(join(W.meta_lines(st, tasked, 60), "\n"))
    @test occursin("agent  \u2733 Count to forty", lines) && !occursin("T to", lines)
    st.sessions = [row(:agent, tasked.ref; title = W.CLEARED_TITLE, bell = true)]
    lines = unstyled(join(W.meta_lines(st, tasked, 70), "\n"))
    @test occursin(string("agent  waiting on you · ", W.CLEARED_TITLE, "  /cleared"), lines)
    st.sessions = [row(:shell, tasked.ref; title = W.CLEARED_TITLE)]
    lines = unstyled(join(W.meta_lines(st, tasked, 60), "\n"))
    @test occursin(string("shell  ", W.CLEARED_TITLE), lines) && !occursin("t to open", lines)
    # A retitle the watcher heard reaches the pane on the next wake, without
    # the metadata being read again; and costs no refilter.
    st.sessions = [row(:agent, tasked.ref; title = W.CLEARED_TITLE)]
    now_ = [row(:agent, tasked.ref; title = "\u2733 Count to forty")]
    @test W.sessions_changed(now_, st.sessions) && !W.sessions_changed(now_, now_)
    @test W.sessions_changed(W.Session[], st.sessions)          # one went away
    @test W.sessions_changed([row(:agent, tasked.ref; dead = true)], [row(:agent, tasked.ref)])
    @test W.sessions_changed([row(:agent, "someone/else#1")], [row(:agent, tasked.ref)])
    # A bell set or cleared is a change the `running` lines show, so it hands
    # the list over too: `waiting on you` stood beside a `T` pane after the
    # attach had cleared the bell, the refilter alone reading it.
    @test W.sessions_changed([row(:agent, tasked.ref; bell = true)], [row(:agent, tasked.ref)])
    @test W.sessions_changed([row(:agent, tasked.ref)], [row(:agent, tasked.ref; bell = true)])
    st.relisted = now_; st.rerang = false
    @test W.rerang!(st) && st.relisted === nothing && st.sessions === now_
    @test occursin("Count to forty", unstyled(join(W.meta_lines(st, tasked, 60), "\n")))
    @test !W.rerang!(st)
    @test !occursin("/cleared", lines)
    # Another item's session in the copy this item would open in is said,
    # with the key that takes it over: an empty `running` read as nothing
    # running when an agent was there on another item, and `T` landed in it.
    # Read off the sessions as the pane is drawn, against the copy the fetch
    # found, so a `T` that takes one over is the item's own at the next wake.
    theirs = row(:agent, "someone/else#1")
    @test isempty(W.taken_in(tasked, "", [theirs]))
    @test W.taken_in(tasked, "/tmp/x", [theirs, row(:shell, tasked.ref)]) == [theirs]
    @test isempty(W.taken_in(tasked, "/tmp/x", [row(:shell, "")]))   # untagged: nobody's
    st.metakey = tasked.url; st.itemcopy = "/tmp/x"
    st.sessions = [row(:agent, "someone/else#1"; title = "\u2733 Fix the thing")]
    lines = unstyled(join(W.meta_lines(st, tasked, 60), "\n"))
    @test occursin("running", lines)
    @test occursin("agent  someone/else#1's · \u2733 Fix the thing", lines)
    @test !occursin("takes it over", lines)
    st.sessions = [row(:agent, tasked.ref; title = "\u2733 Fix the thing")]   # taken over
    lines = unstyled(join(W.meta_lines(st, tasked, 60), "\n"))
    @test occursin("agent  \u2733 Fix the thing", lines) && !occursin("'s", lines)
    st.sessions = W.Session[]; st.itemcopy = ""
    # And the rows the questions carry for it, kind-aware.
    @test W.taken_note(tasked, "/tmp/x", :agent, [theirs]) ==
          [W.noterow("running", "someone/else#1's agent"),
           W.noterow("", "going in takes the agent over")]
    @test W.taken_note(tasked, "/tmp/x", :shell, [theirs]) ==
          [W.noterow("running", "someone/else#1's agent")]
    @test W.taken_note(tasked, "/tmp/x", :shell, [theirs, row(:shell, "a/b#2")]) ==
          [W.noterow("running", "a/b#2's shell, someone/else#1's agent"),
           W.noterow("", "going in takes the shell over")]
    # The item whose branch the copy is on is named on the row above, so its
    # sessions go by their kind alone, both of them on one row.
    @test W.taken_note(tasked, "/tmp/x", :shell,
                       [theirs, row(:shell, "someone/else#1")]; owner = "someone/else#1") ==
          [W.noterow("running", "shell and agent"), W.noterow("", "going in takes the shell over")]
    @test W.taken_note(tasked, "/tmp/x", :shell, [row(:shell, tasked.ref)]) == String[]
end

@testset "an agent's bell is a seen bit" begin
    # The agent's `Stop` hook rings the pane, tmux keeps the bell while nobody
    # is attached, and the browser reads it as the third reason a row is
    # unread. `T` clears it by looking; every mark clears it by hand, since
    # a reason left standing beside the stamp would keep the row unread
    # whatever was pressed - the woken-snooze rule; `z` rings it again.
    if W.mux_bin() === nothing
        @info "no tmux; skipping the bell-as-seen-bit test"
    else
        st = mkstate(); st.filters = W.everything(); W.refilter!(st)
        ctrl = W.Controller(); ctrl.running = true
        it = st.items[st.sel]
        state = read(W.localfile(), String)
        keep = W.LOCAL[]
        W.LOCAL[] = fresh_local()
        now = W.ts("2026-09-12T12:00:00Z")
        wt = mktempdir()
        n = W.mux_name(W.SESSION_PREFIX, wt, "main", string(it.number); kind = :agent)
        W.mux_kill(n)
        try
            @test first(W.mux_start(n, wt, "sleep 120"))
            @test W.mux_tag!(n; worktree = wt, kind = :agent, item = it.ref, url = it.url)
            # Read, and quiet: nothing to say.
            W.mark_done_moved([it.url], now)
            @test isempty(W.rang_urls())
            W.refilter!(st)
            @test W.seen_of(it, W.Marks(st, now)) === :done
            # It rings. The listing says which item, `refilter!` takes it, and
            # the row is unread with `agent` as the first word of why.
            @test W.mux_ring!(n); sleep(0.2)
            @test W.rang_urls() == Set([it.url])
            W.refilter!(st)
            @test it.url in st.rang
            @test W.seen_of(it, W.Marks(st, now)) === :unread
            @test first(W.moved_words(it, W.Marks(st, now))) == "agent"
            # `e` reads it: the stamp is written and the bell is cleared with
            # it, so the row is read in the same frame and stays so.
            i = findfirst(x -> x.url == it.url, st.items)
            i === nothing || (st.sel = i)
            @test W.handle!(st, Int('e'), ctrl, now) === :ok
            @test st.status == "done"
            @test isempty(W.rang_urls())
            @test W.seen_of(it, W.Marks(st, now)) === :done
            # `z` puts the bell back with the stamp.
            W.handle!(st, Int('z'), ctrl); sleep(0.2)
            @test W.rang_urls() == Set([it.url])
            W.refilter!(st)
            @test W.seen_of(it, W.Marks(st, now)) === :unread
            # The shell's marks go through `mark_done_moved`, and clear it too.
            @test W.mark_done_moved([it.url], now) == 1
            @test isempty(W.rang_urls())
            W.refilter!(st)
            @test isempty(st.rang)
            # `wl unread` reads the same bit: rung, the item is on its list.
            @test W.mux_ring!(n); sleep(0.2)
            @test it.url in W.unread_marks(now).rang
            # The poll notices a change the frame has not taken, and only that.
            @test W.rang_urls() != st.rang
            st.rerang = false
            wk = W.Controller(); wk.running = true; st.wake = wk
            W.SESSIONS_EVERY[] = 0.05
            W.watch_sessions!(st)
            for _ in 1:40; wk.woken && break; sleep(0.05); end
            @test wk.woken && st.rerang
            @test W.rerang!(st)          # the wake's half: the sessions taken again
            @test it.url in st.rang && !st.rerang
            # And the sessions with it, as the `running` lines read them.
            @test only(filter(x -> x.name == n, st.sessions)).bell
            take!(wk.events); wk.woken = false; sleep(0.3)
            @test !wk.woken              # nothing changed since, so no wake
            # And it is not a poll: with a session of ours up, the command pipe
            # is open and subscribed, and the bell going quiet is heard on it.
            c = W.mux_pipe()
            @test c !== nothing && c.bells
            @test W.mux_seen!(n)
            for _ in 1:60; wk.woken && break; sleep(0.05); end
            @test wk.woken && st.rerang
            @test W.rerang!(st) && isempty(st.rang)
            # The look that cleared it clears `waiting on you` in the same
            # wake: the sessions are handed over for a bell as for a title.
            @test !only(filter(x -> x.name == n, st.sessions)).bell
            # Not a bare `take!`: a wake that did not come would have it
            # block until the child's exit woke this two minutes on.
            isready(wk.events) && take!(wk.events); wk.woken = false
            # A child that exits is heard on it too. Its pane is kept, so
            # nothing ended and the pane's own client was told nothing: the
            # list changing is the wake, and the pane on screen reads again
            # on it and at no other time.
            n2 = W.mux_name(W.SESSION_PREFIX, wt, "main", string(it.number))
            W.mux_kill(n2)
            @test first(W.mux_start(n2, wt, "echo bye; sleep 1"))
            v = W.pane_view(n2, "brief", ctrl)
            @test v !== nothing && W.pane_sync!(v, ctrl)
            for _ in 1:200
                if wk.woken
                    take!(wk.events); wk.woken = false
                    W.rerang!(st); W.onwake!(v, ctrl)
                    v.child.exited === nothing || break
                end
                sleep(0.05)
            end
            @test v.child.client !== nothing && v.child.exited == 0
            @test occursin("exited with status 0", v.child.status)
            @test any(l -> occursin("bye", unstyled(l)), v.child.frame)
            s = only(filter(x -> x.name == n2, st.sessions))
            @test s.dead
            W.closeview!(v)
            @test !W.mux_alive(n2)
            for _ in 1:60; wk.woken && break; sleep(0.05); end
            W.rerang!(st); isready(wk.events) && take!(wk.events); wk.woken = false
            # The last session of ours ending closes it, since it would keep a
            # server up for nothing - unless this server has others of ours.
            W.mux_kill(n)
            if isempty(W.mux_sessions(W.SESSION_PREFIX))
                for _ in 1:60; W.mux_pipe() === nothing && break; sleep(0.05); end
                @test W.mux_pipe() === nothing && c.dead
            end
        finally
            W.SESSIONS_EVERY[] = 2.0
            W.mux_kill(n)
            W.LOCAL[] = keep
            write(W.localfile(), state)
        end
    end
end

@testset "the process is called wl" begin
    # `uv_set_process_title` reaches the command line - which is what `ps`'s
    # full line and tmux's automatic window name read - and the comm name,
    # which is htop's default column; `prctl` reached only the second and
    # `exec -a` in `bin/wl` neither. With the arguments, so a refresh in a
    # process list is not the browser - and the comm name is the bare name,
    # not the title cut at fifteen bytes.
    @test W.name_process!(["refresh", "--backlog"]; name = "wl-test")
    if Sys.islinux()
        @test strip(read("/proc/self/comm", String)) == "wl-test"
        @test startswith(read("/proc/self/cmdline", String), "wl-test refresh --backlog\0")
    end
    W.name_process!(; name = "julia")
end

@testset "a resize is an event on the loop" begin
    # SIGWINCH through libuv, on the loop the key loop waits on: a `ResizeEvent`
    # arrives on the controller's channel, and none does once the watch is
    # stopped. Raised by hand, since there is no terminal here to narrow.
    if !Sys.iswindows()
        ctrl = W.Controller()
        ctrl.running = true
        stop = W.watch_winch!(ctrl)
        try
            ccall(:kill, Cint, (Cint, Cint), getpid(), W.SIGWINCH)
            t = @async take!(ctrl.events)
            @test timedwait(() -> istaskdone(t), 5.0) === :ok
            @test fetch(t) isa W.ResizeEvent
        finally
            stop()
        end
        sleep(0.1)
        ccall(:kill, Cint, (Cint, Cint), getpid(), W.SIGWINCH)
        sleep(0.2)
        @test !isready(ctrl.events)
        # And a controller that is not running is not told: the event would sit
        # on a channel nobody is going to read.
        ctrl.running = false
    end
    # The default answer to a resize is nothing to do but redraw, which the
    # loop does regardless.
    @test W.onresize!(mkstate(), W.Controller()) === nothing
end

@testset "a wake is a level, and never blocks the task that raises it" begin
    # A hosted pane's reader raises one per `%output` line, and the loop that
    # takes them blocks on a reply only that reader can deliver. With the
    # queue at sixty-four, a burst of that many lines - a child clearing to
    # the alternate screen, `git log` into a pager - blocked the reader with
    # the reply behind it: five seconds, `session ended`, an empty frame.
    ctrl = W.Controller()
    ctrl.running = true
    t = @async for _ in 1:500
        W.wake!(ctrl)
    end
    @test timedwait(() -> istaskdone(t), 5.0) === :ok      # never blocked
    @test length(ctrl.events.data) == 1                     # one wake, queued once
    # Taken the way the loop takes it, the next wake queues again.
    @test take!(ctrl.events) isa W.WakeEvent
    ctrl.woken = false
    @test W.wake!(ctrl) && length(ctrl.events.data) == 1
    # Not running, or closed: nothing is queued, since nobody is reading.
    ctrl.running = false
    @test !W.wake!(ctrl)
end

@testset "the title bar follows the selection" begin
    # `wl JuliaLang/julia#1` while that is the item, `wl` on the import row,
    # and a dialog over the browser leaves the title to what is under it:
    # the question is about the item, and the tab should go on saying which.
    st = mkstate()
    it = st.items[st.sel]
    @test W.viewtitle(st) == string("wl ", it.repo, "#", it.number)
    ctrl = W.Controller()
    W.push_view!(ctrl, st)
    @test W.stacktitle(ctrl.stack) == W.viewtitle(st)
    W.push_view!(ctrl, W.ConfirmView("Sure?", String[], ["y" => () -> nothing]))
    @test W.viewtitle(last(ctrl.stack)) === nothing
    @test W.stacktitle(ctrl.stack) == W.viewtitle(st)
    st.sel = 0
    @test W.stacktitle(ctrl.stack) == "wl"
    @test W.stacktitle(W.View[]) == "wl"
    # An adopted branch has no number; it is named by its branch.
    br = W.Item(url = "local:o/r#wip", ref = "r#wip", repo = "o/r", number = 0,
                title = "a branch", branch = "wip")
    st2 = W.BState([br], "t"); st2.sel = 1
    @test W.viewtitle(st2) == "wl o/r wip"
end

@testset "the mark in front of a list row" begin
    # GitHub's icon beside each row: which kind it is by shape, and how it
    # stands by the colour of the square after it, which is all it colours.
    at(; kw...) = W.Item(; url = "https://github.com/o/r/pull/1", ref = "r#1",
                         repo = "o/r", number = 1, title = "t", kw...)
    marks(it, mark, face) = (m = W.kind_mark(it); unstyled(m) == mark * "\u25aa" &&
                             faces(m) == ["\u25aa" => face])
    @test marks(at(is_pr = false, state = "OPEN"), "\u2299", W.THEME.open)
    @test marks(at(is_pr = false, state = "CLOSED"), "\u2299", W.THEME.closed)
    @test marks(at(is_pr = true, state = "OPEN"), "\u2443", W.THEME.open)
    @test marks(at(is_pr = true, state = "OPEN", draft = true), "\u2443", W.THEME.draft)
    @test marks(at(is_pr = true, state = "MERGED"), "\u2443", W.THEME.merged)
    # Closed over draft, as GitHub has it: how it ended is what it is now.
    @test marks(at(is_pr = true, state = "CLOSED", draft = true), "\u2443", W.THEME.closed)
    # A row with no state yet is open.
    @test marks(at(is_pr = true), "\u2443", W.THEME.open)
    @test marks(W.Item(url = "local:o/r#wip", ref = "r#wip", repo = "o/r", number = 0,
                       title = "b", branch = "wip"), "\u2387", W.THEME.draft)
    # On the row, between the guest's column and the ref, and two columns wide.
    it = fixture_item("merged")
    st = W.BState([it], "t")
    @test occursin(string(" \u2443\u25aa", it.ref, " "), unstyled(ansi(W.render_frame(st, 150, 40))))
    @test all(l -> width(l) == 150, split(frame(st, 150, 40), "\n"))
end

@testset "what the number is of, beside it" begin
    # `julia#62452` says neither issue nor pull request, and which it is
    # decides what the keys under it do - so the word is between the number
    # and the title, on the pane's header and the title bar both, with the
    # state in front once it is over.
    say(it) = unstyled(W.kind_phrase(it))
    issue = fixture_item("an issue")
    pr = fixture_item("yours, open, with a branch and labels")
    @test say(issue) == "issue" && say(pr) == "pull request"
    @test say(fixture_item("a draft")) == "draft pull request"
    @test say(fixture_item("merged")) == "merged pull request"
    closed = fixture_item("closed")
    @test say(closed) == string("closed ", closed.is_pr ? "pull request" : "issue")
    @test faceon(W.THEME.merged, W.kind_phrase(fixture_item("merged")))
    @test faceon(W.THEME.closed, W.kind_phrase(closed))
    @test say(W.Item(url = "local:o/r#wip", ref = "r#wip", repo = "o/r", number = 0,
                     title = "a branch", branch = "wip")) == "branch"
    st = W.BState([issue, pr], "t")
    drawn(i) = (st.sel = i; st.loaded = string(st.items[i].url, ":", st.mode);
                split(frame(st, 150, 40), "\n"))
    lines = drawn(findfirst(x -> x.url == issue.url, st.items))
    # The title bar, and the header over the detail pane.
    @test occursin(string(issue.ref, "  issue  ", first(issue.title, 20)), unstyled(lines[1]))
    @test any(l -> occursin(string(issue.ref, "  issue  "), unstyled(l)), lines[2:6])
    lines = drawn(findfirst(x -> x.url == pr.url, st.items))
    @test occursin(string(pr.ref, "  pull request  "), unstyled(lines[1]))
end
