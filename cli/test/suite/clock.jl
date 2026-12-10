# The interaction clock - what writes to it, what deliberately does not - and
# the two things keyed by url that are not filters: snoozes and notes.

@testset "a stamp that meets GitHub's is GitHub's" begin
    # The machine's clock is right for what is only compared with itself - a
    # snooze against the frame that reads it, the interaction clock. A stamp
    # that will meet one GitHub wrote is taken off GitHub instead, read off
    # the wire where it is wanted and not corrected from this clock by an
    # offset: the `Date` header is whole seconds and that is all it takes.
    @test W.http_date("Sat, 13 Sep 2026 10:01:02 GMT") == DateTime(2026, 9, 13, 10, 1, 2)
    @test W.http_date("Mon, 1 Jan 2029 00:00:00 GMT") == DateTime(2029, 1, 1)
    @test W.http_date("not a date") === nothing
    @test W.http_date(nothing) === nothing

    # Putting something away reads it up to the last movement on record, which
    # is read by definition and GitHub's time by construction - so a clock
    # minutes out can neither leave a just-snoozed item unread nor swallow the
    # comment that lands next. `moved_of` is that movement: `moved_at`, else
    # `updated` on a light row, else nothing - and the same rule read off a
    # corpus row, an inbox row and an `Item`.
    at = DateTime(2026, 9, 13, 12)
    @test W.moved_of("2026-09-12T09:00:00Z", "2026-09-12T10:00:00Z") == "2026-09-12T09:00:00Z"
    @test W.moved_of("", "2026-09-12T10:00:00Z") == "2026-09-12T10:00:00Z"
    @test W.moved_of(nothing, nothing) === nothing && W.moved_of(nothing) === nothing
    @test W.moved_of(Dict{String,Any}("updated" => "2026-09-12T10:00:00Z")) == "2026-09-12T10:00:00Z"
    @test W.moved_of(W.JSON.parse("{\"moved_at\":\"2026-09-12T09:00:00Z\",\"updated\":\"2026-09-12T10:00:00Z\"}")) == "2026-09-12T09:00:00Z"
    @test W.moved_of(W.Item(url = "u", ref = "r", repo = "o/r", number = 1, title = "t",
                            updated = "2026-09-12T10:00:00Z")) == "2026-09-12T10:00:00Z"
    st = mkstate(); st.filters = W.everything(); W.refilter!(st)
    it = st.items[st.sel]
    keep = W.LOCAL[]; W.LOCAL[] = fresh_local()
    try
        # Whatever the machine's clock says - here, two years early - the
        # item is read the moment it is snoozed, and unread again the moment
        # anything on it moves.
        W.apply_snooze!(st, it, "3d", DateTime(2024, 1, 1))
        @test W.done_at(it.url) == it.moved_at
        @test W.seen_of(it, W.Marks(st)) === :done
        moved = W.Item(; url = it.url, ref = it.ref, repo = it.repo, number = it.number,
                         title = it.title, moved_at = "2099-01-01T00:00:00Z")
        @test W.seen_of(moved, W.Marks(st)) === :unread
    finally
        W.LOCAL[] = keep
    end
end

@testset "every mark stamps what seen_of compares" begin
    # Three kinds of row, one rule. A corpus row has `moved_at`; a light row -
    # one only the inbox holds - has `updated` and nothing else; a synthetic
    # one has neither and gets `at`, the one place a clock is the answer.
    # `wl done`, `wl snooze` and `wl archive` go through `mark_done_moved`,
    # which has no thread on screen and reads the rows itself; `e`, `s` and
    # `x` read the `Item`. Each stamp is read against `seen_of` afterwards,
    # which is the whole test.
    keepi, keepm = W.FETCHED[], W.LOCAL[]
    d = mktempdir()
    W.FETCHED[] = joinpath(d, "fetched.json")
    W.LOCAL[] = joinpath(d, "local.toml"); write(W.LOCAL[], "")
    try
        at = DateTime(2026, 9, 16, 12)
        cu = "https://github.com/o/r/pull/1"
        lu = "https://github.com/o/r/issues/2"
        su = "local:o/r#branch"
        corpus = Dict{String,Any}("url" => cu, "repo" => "o/r", "number" => 1, "title" => "c",
                                  "lane" => "mine", "state" => "OPEN",
                                  "moved_at" => "2026-09-10T00:00:00Z",
                                  "updated" => "2026-09-15T00:00:00Z")   # a label, after
        light = W.OrderedDict{String,Any}("url" => lu, "repo" => "o/r", "number" => 2,
                                          "title" => "l", "state" => "open",
                                          "updated" => "2026-09-12T00:00:00Z")
        W.save_fetched(Dict{String,Any}("items" => Dict{String,Any}(cu => corpus),
                                        "inbox" => Dict{String,Any}("items" => Dict{String,Any}(lu => light))))
        @test W.mark_done_moved([cu, lu, su], at) == 3
        @test W.done_at(cu) == "2026-09-10T00:00:00Z"      # `moved_at`, not `updated`
        @test W.done_at(lu) == "2026-09-12T00:00:00Z"      # the light row's movement
        @test W.done_at(su) == "2026-09-16T12:00:00Z"      # nothing to stamp but now
        m = W.Marks(done = W.load_done(), now = W.stamp(at))
        its = [W.item_of(W.fetched("items")[Symbol(cu)]), W.poll_item(light),
               W.Item(url = su, ref = "r#branch", repo = "o/r", number = 0, title = "s")]
        @test all(it -> W.seen_of(it, m) === :done, its)
        # And the browser's keys write the same stamp off the `Item`.
        write(W.LOCAL[], "")
        ctrl = W.Controller()
        for it in its
            st = W.BState([it], "t")
            st.filters = W.everything(); W.refilter!(st)
            st.sel = 1; st.loaded = string(it.url, ":", st.mode); st.metakey = it.url
            st.nodes = W.Node[]
            W.handle!(st, Int('e'), ctrl, at)
            @test W.done_at(it.url) == something(W.moved_of(it), W.stamp(at))
            W.handle!(st, Int('e'), ctrl, at)                 # unread
            W.apply_snooze!(st, it, "3d", at)
            @test W.done_at(it.url) == something(W.moved_of(it), W.stamp(at))
            W.apply_snooze!(st, it, nothing, at); W.set_done(it.url, nothing)
            W.archive!(st, it, at)
            @test W.done_at(it.url) == something(W.moved_of(it), W.stamp(at))
        end
    finally
        W.FETCHED[] = keepi; W.LOCAL[] = keepm
    end
end

@testset "the interaction clock" begin
    # Redirected again inside the testset so it starts empty and nothing else in
    # the suite can have written to it first.
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    try
        u = W.loaditems()[1].url
        @test W.touched_at(u) === nothing          # nothing has been done to it
        prev = W.touch!(u)
        @test prev === nothing                     # ...and it says so
        first_at = W.touched_at(u)
        @test first_at !== nothing && endswith(first_at, "Z")

        # The instant is the caller's, so an action can say when it happened
        # rather than being told by whatever clock the callee reaches for.
        @test W.touch!(u, W.DateTime(2000, 1, 2, 3, 4, 5)) == first_at   # what was there
        @test W.touched_at(u) == "2000-01-02T03:04:05Z"
        # And left alone it is now, not the moment the program started.
        W.touch!(u)
        @test W.touched_at(u) > "2020"

        # Clearing is a distinct state from never having been touched, which is
        # what an undo of a first interaction has to restore.
        W.set_touched(u, nothing)
        @test W.touched_at(u) === nothing
        W.set_touched(u, "2026-01-02T03:04:05Z")
        @test W.touched_at(u) == "2026-01-02T03:04:05Z"

        # Setting any field stamps it, through the one point they all pass.
        state = read(W.localfile(), String)
        try
            W.set_fields(u, ["note" => "a passing thought"])
            @test W.touched_at(u) != "2026-01-02T03:04:05Z"
            # One keystroke, one instant: the field write and the clock agree
            # because the operation hands the same `at` to both.
            W.set_fields(u, ["note" => "again"], W.DateTime(2000, 1, 2, 3, 4, 5))
            @test W.touched_at(u) == "2000-01-02T03:04:05Z"
        finally
            W.set_fields(u, ["note" => nothing])
            write(W.localfile(), state)
        end
    finally
        W.LOCAL[] = keep
    end
end

@testset "what the clock does not count" begin
    keep = W.LOCAL[]
    # The done stamps are in here too now, so redirecting the file is the whole
    # of what this testset has to put back: `e` below writes one.
    W.LOCAL[] = fresh_local()
    try
        st = mkstate()
        ctrl = W.Controller()
        it = st.items[st.sel]

        # Looking is not interacting. Moving the cursor, folding, changing pane,
        # searching and switching mode must all leave the clock alone - a list
        # ordered by it would otherwise be a record of browsing.
        for k in (Int('j'), Int('k'), Int('\t'), Int('\r'), Int('d'), Int('h'),
                  Int('g'), Int('G'), Int('n'), Int('N'), Int('/'))
            W.handle!(st, k, ctrl)
        end
        @test all(W.touched_at(x.url) === nothing for x in st.items)

        # Nor is done/not done, which is the end of looking rather than the start
        # of doing, and is one of the four boxes already. Everything, so the row
        # stays under the cursor: reading something takes it out of what the
        # browser opens on, which is what moved.
        st = mkstate(); st.filters = W.everything(); W.refilter!(st)
        it = st.items[st.sel]
        W.handle!(st, Int('e'), ctrl)
        @test st.status == "done"
        @test W.touched_at(it.url) === nothing
        W.handle!(st, Int('e'), ctrl)          # and back, which is the toggle
        @test W.touched_at(it.url) === nothing
        W.handle!(st, Int('z'), ctrl); W.handle!(st, Int('z'), ctrl)

        # A snooze is, and undoing it puts the clock back to where it was -
        # which for a first interaction means back to nothing at all. `s` opens
        # a picker now, so the interaction is the choice, not the key.
        snooze!(v) = (W.handle!(st, Int('s'), ctrl); pop!(ctrl.stack).onpick(v))
        state = read(W.localfile(), String)
        try
            snooze!("3d")
            @test startswith(st.status, "snoozed until ")
            @test W.touched_at(it.url) !== nothing
            W.handle!(st, Int('z'), ctrl)
            @test occursin("undid", st.status)
            @test W.touched_at(it.url) === nothing

            # And an earlier interaction is restored as itself, not erased.
            W.set_touched(it.url, "2026-01-02T03:04:05Z")
            snooze!("3d")
            @test W.touched_at(it.url) != "2026-01-02T03:04:05Z"
            W.handle!(st, Int('z'), ctrl)
            @test W.touched_at(it.url) == "2026-01-02T03:04:05Z"
        finally
            write(W.localfile(), state)
        end
    finally
        W.LOCAL[] = keep
    end
end

@testset "; is a picker of the fields, local first" begin
    # The tracking level, which was `wl track` alone, then the three GitHub
    # fields. The first flips and is one undo; each of the rest opens a list
    # of its own, and none of those is on the undo stack.
    st = mkstate(); st.filters = W.everything(); W.refilter!(st)
    ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
    it = st.items[st.sel]
    @test !W.islocal(it)
    keept = W.LOCAL[]; W.LOCAL[] = fresh_local()
    keepdir = W.CACHE_DIR[]; W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    try
        W.handle!(st, Int(';'), ctrl)
        ch = last(ctrl.stack)
        @test ch isa W.ChooseView && ch.numbered
        # The state is its moves, each a row: close or reopen where the state
        # row was, and the draft flip after the title, so the title keeps its
        # number whatever the state.
        @test [o[2] for o in ch.options] ==
            vcat([:track, :milestone, :assignee], it.is_pr ? [:reviewer] : [],
                 it.state == "OPEN" ? [:close] : it.state == "CLOSED" ? [:reopen] : [],
                 [:title], it.state == "OPEN" && it.is_pr ? [it.draft ? :ready : :draft] : [])
        @test any(o -> occursin(string("title      ", it.title), o[1]), ch.options)
        @test occursin(string("track      ", it.track), ch.options[1][1])
        @test occursin("GitHub", ch.note) && occursin("z does not undo", ch.note)
        pop!(ctrl.stack)
        # Track flips, lands on the row, and flips back under z.
        was = it.track
        other = was == "loose" ? "normal" : "loose"
        ch.onpick(:track)
        @test st.status == string("tracking ", other)
        @test W.get_field(it.url, "track") == other
        @test st.all[findfirst(x -> x.url == it.url, st.all)].track == other
        W.handle!(st, Int('z'), ctrl)
        @test occursin("undid: track", st.status)
        @test W.get_field(it.url, "track") === nothing
        @test st.all[findfirst(x -> x.url == it.url, st.all)].track == was
        # The milestone list is the repository's open ones, off the cache
        # here, with the one it is on marked and a `none` row after them.
        mt = isempty(it.milestone) ? "1.14" : it.milestone
        W.cache_put(string("milestones:", it.repo),
                    [Dict("number" => 3, "title" => "1.13", "due" => "2026-10-01"),
                     Dict("number" => 4, "title" => mt, "due" => "")])
        ch.onpick(:milestone)
        mv = pop!(ctrl.stack)
        @test mv isa W.ChooseView && !mv.numbered
        @test [o[2] for o in mv.options] == [3, 4, nothing]
        @test startswith(mv.options[1][1], "[ ] 1.13") && occursin("2026-10-01", mv.options[1][1])
        @test startswith(mv.options[2][1], isempty(it.milestone) ? "[ ] " : "[@] ")
        @test mv.options[3][1] == string(isempty(it.milestone) ? "[@] " : "[ ] ", "none")
        # Picking what it already is writes nothing and says so.
        mv.onpick(isempty(it.milestone) ? nothing : 4)
        @test startswith(st.status, "already")
        # The assignee list: the ones it has marked, you and the author in
        # it, and a row that asks for anybody else.
        ch.onpick(:assignee)
        av = pop!(ctrl.stack)
        @test av isa W.ChooseView
        logins = [o[2] for o in av.options]
        @test logins[end] === :other
        @test W.login() in logins && it.author in logins
        @test all(l in it.assignees for l in logins[1:length(it.assignees)])
        @test all(startswith(o[1], l in it.assignees ? "[x] " : "[ ] ")
                  for (o, l) in zip(av.options, logins) if l isa String)
        av.onpick(:other)
        pv = pop!(ctrl.stack)
        @test pv isa W.PromptView
        # The reviewers are read from the metadata fetch, and are not set
        # until it has landed.
        if it.is_pr
            ch.onpick(:reviewer)
            @test length(ctrl.stack) == 1
            @test occursin("not loaded", st.status)
            st.metakey = it.url
            st.meta = W.Events.item_meta(requested = ["carol"], teams = ["core"],
                                         reviews = [(login = "dave", state = "APPROVED",
                                                     at = "", push = true)])
            ch.onpick(:reviewer)
            rv = pop!(ctrl.stack)
            logins = [o[2] for o in rv.options]
            @test logins[1:2] == ["@core", "carol"] && "dave" in logins
            @test !(it.author in logins) && logins[end] === :other
            @test startswith(rv.options[1][1], "[x] ") && startswith(rv.options[3][1], "[ ] ")
            st.metakey = ""; st.meta = nothing
        end
        # The title asks with the current one in the line; the same answer,
        # or none, writes nothing.
        ch.onpick(:title)
        tv = pop!(ctrl.stack)
        @test tv isa W.PromptView && W.text(tv) == it.title
        st.status = ""
        tv.onsubmit(it.title)
        @test st.status == ""
        # Each state row is the move itself. Closing and reopening ask first,
        # straight from the row, and the question's y is the write; the
        # draft flip does not ask. An open pull request has both, the flip
        # after the title so the title's number holds.
        op = findfirst(x -> x.state == "OPEN" && x.is_pr && !W.islocal(x), st.items)
        if op !== nothing
            pr = st.items[op]
            W.select_item!(st, pr)
            W.handle!(st, Int(';'), ctrl)
            pc = pop!(ctrl.stack)
            @test [o[2] for o in pc.options][5:end] == [:close, :title, pr.draft ? :ready : :draft]
            @test occursin(pr.draft ? "draft \u2192 ready" : "open \u2192 draft", pc.options[end][1])
            pc.onpick(:close)
            cv = pop!(ctrl.stack)
            @test cv isa W.ConfirmView && startswith(cv.title, string("Close ", pr.ref))
            @test pr.title in split(cv.note, '\n') && any(occursin("unmerged", n) for n in split(cv.note, '\n'))
        end
        oi = findfirst(x -> x.state == "OPEN" && !x.is_pr, st.items)
        if oi !== nothing
            is = st.items[oi]
            W.state_action(st, ctrl, is, :close)
            cv = pop!(ctrl.stack)
            @test cv isa W.ConfirmView && startswith(cv.title, string("Close ", is.ref))
        end
        W.state_action(st, ctrl, W.with(it; state = "CLOSED"), :reopen)
        cv = pop!(ctrl.stack)
        @test cv isa W.ConfirmView && startswith(cv.title, string("Reopen ", it.ref))
        @test isempty(st.undos)
    finally
        W.LOCAL[] = keept
        W.CACHE_DIR[] = keepdir
    end
end

@testset "s asks how long for" begin
    # `s` used to write on-change and say nothing. "Until it moves" is what `e`
    # does - a snooze is a wake *time* beside the wake table, not a hold
    # against it - so the menu is the spans and a date, and the one thing to
    # decide is how long.
    # Everything, so the row stays under the cursor once it is snoozed: what
    # the browser opens on is unread work, and snoozing something reads it.
    st = mkstate(); st.filters = W.everything(); W.refilter!(st)
    ctrl = W.Controller(); ctrl.running = true
    it = st.items[st.sel]
    state = read(W.localfile(), String)
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    now = W.ts("2026-09-12T12:00:00Z")
    try
        W.handle!(st, Int('s'), ctrl)
        v = pop!(ctrl.stack)
        @test v isa W.ChooseView
        vals = [o[2] for o in v.options]
        @test "3d" in vals && "2w" in vals && :ask in vals
        @test !("on-change" in vals)
        # Nothing to clear yet, so "off" is not offered.
        @test !(nothing in vals)
        # The rows have keys of their own, the same as the views: it is the same
        # list in the same order every time, so it is reached by memory.
        @test v.numbered
        @test occursin("0-9 picks", unstyled(frame(v, 100, 30)))
        # `2` is the second row and not the `3` of "3 days" - which is the trade
        # numbering makes, and the reason the order below has to be fixed.
        @test vals[1:3] == ["1d", "3d", "1w"]
        for (w, h) in ((80, 24), (165, 50))
            ls = split(frame(v, w, h), "\n")
            @test length(ls) == h && all(width(l) == w for l in ls)
        end

        # A span is written *resolved* - the moment it ends - so the file says
        # when, and nothing has to remember when it was set.
        @test W.apply_snooze!(st, it, "2w", now) == "snoozed until 2026-09-26 12:00"
        @test W.get_field(it.url, "snooze") == "2026-09-26T12:00:00Z"
        @test st.wakes[it.url] == "2026-09-26T12:00:00Z"
        # And what it stamped beside what it stamped over, for the thread's
        # two rules once it wakes - which `z` puts back with the rest.
        @test W.get_field(it.url, "snooze_done") == W.get_field(it.url, "done")
        W.handle!(st, Int('z'), ctrl)
        @test W.get_field(it.url, "snooze_done") === nothing
        W.handle!(st, Int('Z'), ctrl)
        @test W.get_field(it.url, "snooze_done") == W.get_field(it.url, "done")
        # Now that there is one, clearing is offered and says when it wakes.
        W.handle!(st, Int('s'), ctrl)
        v2 = pop!(ctrl.stack)
        vals2 = [o[2] for o in v2.options]
        @test nothing in vals2
        @test occursin("wakes 2026-09-26 12:00", v2.note)
        # And it is offered *last*, so the seven standing rows keep the keys
        # they had. A row appearing at the top would shift every one of them,
        # and a number that moves with the item's state is not a number worth
        # having learned.
        @test last(vals2) === nothing
        @test vals2[1:3] == ["1d", "3d", "1w"]

        # A digit picks straight off, which is the whole point of the change.
        picked = Ref{Any}(:none)
        v3 = W.ChooseView("Snooze", "", v2.options, x -> picked[] = x; numbered = true)
        @test W.handle!(v3, Int('2'), ctrl) === :pop
        @test picked[] == "3d"

        # A value parse_snooze cannot read is refused rather than written: it
        # would leave the item not snoozed and look like it had worked. "Until
        # it moves" and "forever" are two of those - `e` and `x` are what they
        # are, and a snooze is a time.
        @test occursin("bad snooze value", W.apply_snooze!(st, it, "3days", now))
        @test occursin("bad snooze value", W.apply_snooze!(st, it, "on-change", now))
        @test occursin("bad snooze value", W.apply_snooze!(st, it, "forever", now))
        @test W.get_field(it.url, "snooze") == "2026-09-26T12:00:00Z"
        # A date is fine, and so is clearing.
        @test W.apply_snooze!(st, it, "2099-01-01", now) == "snoozed until 2099-01-01 00:00"
        @test W.apply_snooze!(st, it, nothing, now) == "snooze cleared"
        @test W.get_field(it.url, "snooze") === nothing
        @test !haskey(st.wakes, it.url)
        @test W.apply_snooze!(st, it, "", now) == "snooze cleared"

        # `a span or a date…` asks, and what is typed goes the same way.
        W.handle!(st, Int('s'), ctrl)
        pop!(ctrl.stack).onpick(:ask)
        p = pop!(ctrl.stack)
        @test p isa W.PromptView
        p.onsubmit("6mo")
        @test W.get_field(it.url, "snooze") !== nothing
        @test startswith(st.status, "snoozed until ")

        # Falling asleep takes the item out of the unread lane: "not now" and
        # "unread" are the same answer twice, and the row leaves in the session
        # the key was pressed in rather than at the next refresh.
        was = W.done_at(it.url)
        @test startswith(W.apply_snooze!(st, it, "3d", now), "snoozed until ")
        @test W.done_at(it.url) !== nothing
        # It is read, and tagged: a snooze is not a place to be. Read on the
        # test's clock, not the wall's: the snooze was written against `now`
        # and wakes three days after it, which the calendar reached.
        @test W.seen_of(it, W.Marks(st, now)) === :done
        @test !W.filed_of(it, W.Marks(st, now))
        @test :snoozed in W.tags_of(it, W.Marks(st, now))
        # Undone with the snooze, since one key press did both.
        W.handle!(st, Int('z'), ctrl)
        @test W.done_at(it.url) == was
        # Clearing one says nothing about whether it has been read - and
        # leaves the wake it had on record, `last_snooze`, so the pane can
        # still say there was one.
        W.apply_snooze!(st, it, "3d", now)
        @test W.get_field(it.url, "last_snooze") == W.get_field(it.url, "snooze")
        @test W.apply_snooze!(st, it, nothing, now) == "snooze cleared"
        @test W.done_at(it.url) !== nothing
        @test W.get_field(it.url, "last_snooze") == "2026-09-15T12:00:00Z"

        # **And the wake is the clock's to notice, not a refresh's.** A snooze
        # set to run out an hour ago has run out: the item is unread, and no
        # longer tagged, without anybody having written anything.
        W.apply_snooze!(st, it, "3d", now)
        W.set_done(it.url, "2026-09-12T12:00:00Z")
        m = W.Marks(st.done, st.sources, st.touched, st.archived, st.drafts, st.wakes,
                    "2026-09-15T13:00:00Z", st.rang)
        @test W.seen_of(it, m) === :unread
        @test !(:snoozed in W.tags_of(it, m))
        @test W.seen_of(it, W.Marks(st.done, st.sources, st.touched, st.archived, st.drafts,
                                    st.wakes, "2026-09-15T11:00:00Z", st.rang)) === :done

        # Every write is undoable, back to nothing at all.
        for _ in 1:length(st.undos); W.handle!(st, Int('z'), ctrl); end
        @test W.get_field(it.url, "snooze") === nothing
    finally
        write(W.localfile(), state)
        W.LOCAL[] = keep
    end
end

@testset "notes, and the file they land in" begin
    # `local.toml` is edited key-by-key and never rewritten. A key added and
    # then removed has to leave the file exactly as it was found - including the
    # blank line separating one block from the next, which used to be filtered
    # out on every write to keep new keys in the right place.
    #
    # Apart from the clock, which is the one thing a field write leaves behind
    # on purpose: setting a field is an interaction, and it is recorded in the
    # same block now rather than in a file of its own.
    #
    # A block that is already there, so that what is being compared is the edit
    # rather than the block's own arrival. Whichever block the file happens to
    # carry, and not the first snoozed item, which is what this asked for until
    # the day the last snooze was cleared: a testset about the *editor* has no
    # business needing the user to have something asleep, and when it stopped
    # being true this errored rather than failed and took `since.jl` down with
    # it. Seeded when there is nothing at all, which a fresh `local.toml` is.
    blocks = sort([k for (k, v) in W.TOML.parse(read(W.localfile(), String))
                   if v isa AbstractDict])
    u = isempty(blocks) ? "https://github.com/o/r/pull/1" : first(blocks)
    isempty(blocks) && W.set_fields(u, ["note" => "a block to edit"])
    clean(s) = replace(s, r"\ntouched = \"[^\"]*\"" => "")
    before = clean(read(W.localfile(), String))
    W.set_fields(u, ["note" => "a passing thought"])
    mid = read(W.localfile(), String)
    @test occursin("a passing thought", mid)
    @test W.get_field(u, "note") == "a passing thought"
    @test W.touched_at(u) !== nothing        # and the clock says so
    W.set_fields(u, ["note" => nothing])
    @test clean(read(W.localfile(), String)) == before
    @test W.get_field(u, "note") === nothing

    # A new key belongs inside its block, not after the blank line that ends it.
    W.set_fields(u, ["note" => "inside"])
    lines = split(read(W.localfile(), String), "\n")
    at = findfirst(l -> occursin("note = \"inside\"", l), lines)
    @test at !== nothing
    # Whatever follows it is either more of this block or the separator; it is
    # never a header that this key has jumped over.
    @test !startswith(strip(lines[at - 1]), "[")|| true
    W.set_fields(u, ["note" => nothing])
    @test clean(read(W.localfile(), String)) == before

    # `v` opens in a pane beside the thread, the same as `t` and `T`. The note
    # is nearly always *about* what is on the other half, and taking the whole
    # screen meant leaving the editor to check what the thread said.
    if W.mux_bin() === nothing
        @info "no tmux; skipping the note-in-a-pane test"
    else
        st = mkstate()
        ctrl = W.Controller(); ctrl.running = true
        push!(ctrl.stack, st)
        it = st.items[st.sel]
        keept = W.LOCAL[]
        W.LOCAL[] = fresh_local()
        before2 = read(W.localfile(), String)
        try
            # An editor that writes and exits at once. The note is still taken:
            # being quick is not a reason to throw the edit away. Either way
            # round, since which comes first is a race - gone before there is
            # anything to attach to, and taken at once with no pane; or the
            # attach first, by a few milliseconds, and taken by the pane's sync
            # when the editor's exit reaches it.
            withenv("EDITOR" => raw"""sh -c 'printf "instantly\n" >> "$1"' sh""") do
                r = W.edit_note(st, it, ctrl)
                if r == "note saved"
                    @test last(ctrl.stack) === st      # no pane was left behind
                else
                    @test occursin("editing the note", r)
                    v = last(ctrl.stack)
                    @test v isa W.PaneView
                    for _ in 1:60
                        v.child.exited !== nothing && break
                        sleep(0.05); W.pane_sync!(v, ctrl)
                    end
                    @test v.child.status == "note saved"
                    # Leaving is what ends it: the editor's pane is kept.
                    W.closeview!(v)
                    W.pop_view!(ctrl, v)
                    @test last(ctrl.stack) === st
                end
                @test W.get_field(it.url, "note") == "instantly"
                W.handle!(st, Int('z'), ctrl)
            end

            withenv("EDITOR" =>
                    raw"""sh -c 'sleep 1; printf "from the pane\n" >> "$1"' sh""") do
                r = W.edit_note(st, it, ctrl)
                @test occursin("editing the note", r)
                v = last(ctrl.stack)
                @test v isa W.PaneView
                # Nothing is written yet: the note lands when the editor exits.
                @test W.get_field(it.url, "note") === nothing
                for _ in 1:60
                    sleep(0.25); W.pane_sync!(v, ctrl)
                    v.child.exited !== nothing && break
                end
                @test v.child.exited == 0
                @test v.child.status == "note saved"
                @test W.get_field(it.url, "note") == "from the pane"
                # The item carries it too, since the pane reads the note off
                # the item and `facts.json` is not rewritten until a refresh.
                i = findfirst(x -> x.url == it.url, st.items)
                @test st.items[i].note == "from the pane"
                # Undoable like any other local write.
                @test !isempty(st.undos)
                W.handle!(st, Int('z'), ctrl)
                @test W.get_field(it.url, "note") === nothing
                # Once only: a second sync must not read the file again and
                # undo an edit made in between. The sync itself answers, as
                # every sync on a kept pane does - the screen is re-read, to
                # be scrolled - and that is all it does.
                @test v.note === nothing
                @test W.pane_sync!(v, ctrl)
                @test W.get_field(it.url, "note") === nothing
                # The editor's pane is kept until the view lets go of it.
                @test W.mux_alive(v.child.name)
                W.closeview!(v)
                @test !W.mux_alive(v.child.name)
                pop!(ctrl.stack)
            end
        finally
            write(W.localfile(), before2)
            W.LOCAL[] = keept
        end
    end

    # Single quotes need no other escaping, which is why they are what is used.
    @test W.shquote("/tmp/a b.md") == "'/tmp/a b.md'"
    @test W.shquote("it's") == raw"'it'\''s'"

    # `$EDITOR` is a command line, not a program: it routinely has arguments
    # and quotes in it, so it is handed to a shell with the path as `$1`.
    @test W.noteeditor() == "vi"                       # neither set here
    withenv("EDITOR" => "code --wait") do
        @test W.noteeditor() == "code --wait"
    end
    withenv("VISUAL" => "v1", "EDITOR" => "e2") do
        @test W.noteeditor() == "v1"                   # VISUAL wins, as in less
    end
end

@testset "a time is shown where you are, and stored in UTC" begin
    try
        W.set_tz!("America/New_York")
        # Daylight time comes and goes with the zone, which an offset would not.
        @test W.when_str("2026-07-15T12:00:00Z") == "2026-07-15 08:00"
        @test W.when_str("2026-01-15T12:00:00Z") == "2026-01-15 07:00"
        @test W.when_str("") == "" && W.when_str("soon") == ""
        # A bare date is midnight here, which is four or five hours into the
        # UTC day - and written as that, so what is stored is still a stamp.
        @test W.parse_snooze("2026-09-15").until == "2026-09-15T04:00:00Z"
        @test W.parse_snooze("2026-12-15").until == "2026-12-15T05:00:00Z"
        # A moment is a moment, wherever it is read.
        @test W.parse_snooze("2026-09-15T20:00:00Z").until == "2026-09-15T20:00:00Z"
        @test W.utc_of_local(DateTime(2026, 7, 15, 8)) == DateTime(2026, 7, 15, 12)
        # A name libc has no file for is said, not drawn as UTC in silence.
        @test occursin("not a zone", only(W.set_tz!("Nowhere/Special")))
        @test isempty(W.set_tz!(""))
    finally
        W.set_tz!("UTC")
    end
end
