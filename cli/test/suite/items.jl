# One item: how it is dated, labelled, imported, and re-read when it is stale.

@testset "a row sorts by the movement it shows" begin
    # The order had a clock of its own - the head commit, else the last
    # comment, else `updated` - so a pull request sorted by its last push
    # whatever was said after: GPUCompiler.jl#272, closed with a comment on
    # 2026-10-05 over a head from 2021, read `moved 1d ago` and sorted among
    # the rows of 2021.
    it = W.item_of(Dict{String,Any}(
        "url" => "https://github.com/o/r/pull/272", "repo" => "o/r", "number" => 272,
        "title" => "t", "head_at" => "2021-12-17T02:25:24Z",
        "last_comment_at" => "2026-10-05T16:28:41Z", "updated" => "2026-10-05T16:39:32Z",
        "moved_at" => "2026-10-05T16:28:42Z"))
    none = Dict{String,String}()
    @test W.sortkey(it, none, :moved) == W.moved_of(it) == "2026-10-05T16:28:42Z"
    @test W.sortkey(it, none, :latest) == W.sortkey(it, none, :touched) == W.moved_of(it)
    # Nothing of yours is in it: a comment of your own after theirs moves
    # `updated` and the last comment, and the row stays where their movement
    # put it - which is what leaves `:latest` something to add.
    mine = W.with(it; updated = "2026-10-06T09:00:00Z")
    @test W.sortkey(mine, none, :moved) == "2026-10-05T16:28:42Z"
    @test W.sortkey(mine, Dict(it.url => "2026-10-06T09:00:00Z"), :latest) == "2026-10-06T09:00:00Z"
    # A light row has the poll's clock and nothing else, and that is its
    # movement; an adopted branch has none on record and is dated by its tip.
    @test W.sortkey(W.poll_item(Dict{String,Any}("url" => "https://github.com/o/r/issues/1",
                                                 "repo" => "o/r", "number" => 1,
                                                 "updated" => "2026-09-03T00:00:00Z")),
                    none, :moved) == "2026-09-03T00:00:00Z"
    br = W.Item(url = "local:o/r#topic", ref = "r#topic", repo = "o/r", number = 0,
                title = "t", head_at = "2026-09-04T00:00:00Z")
    @test W.moved_of(br) === nothing && W.sortkey(br, none, :moved) == "2026-09-04T00:00:00Z"
    # And every row of the real facts has one.
    @test all(x -> !isempty(W.sortkey(x, none, :moved)), W.loaditems())
end

@testset "one wording for a relative time, off the clock it is asked at" begin
    # What goes beside every absolute date on screen. Never stored, for the
    # reason above; the frame hands over its `at` and the answer is for it.
    now = W.ts("2026-09-16T12:00:00Z")
    @test W.ago_str("2026-09-16T11:59:30Z", now) == "just now"
    @test W.ago_str("2026-09-16T11:15:00Z", now) == "45m ago"
    @test W.ago_str("2026-09-16T03:00:00Z", now) == "9h ago"
    @test W.ago_str("2026-09-13T12:00:00Z", now) == "3d ago"
    @test W.ago_str("2026-09-13T13:00:00Z", now) == "2d ago"     # floors, like `age`
    @test W.ago_str("2022-03-01T00:00:00Z", now) == "4y ago"
    # A snooze's wake or a milestone is ahead of the clock.
    @test W.ago_str("2026-09-18T12:00:00Z", now) == "in 2d"
    @test W.ago_str("2026-09-16T14:30:00Z", now) == "in 2h"
    @test W.ago_str("2026-09-16T12:00:20Z", now) == "just now"
    # Nothing readable is nothing, not an error: a synthetic row has no dates.
    @test W.ago_str("", now) == "" && W.ago_str("2026-09-16", now) == ""
    # The same instant a week later is a different answer, which is the whole
    # reason it is not kept on the item.
    @test W.ago_str("2026-09-13T12:00:00Z", now + W.Day(7)) == "10d ago"
end

@testset "a label shows the moment it is set" begin
    # facts.json is the item's source and the browser cannot write it, so an
    # item that changes mid-session has to be rebuilt and put back.
    st = mkstate()
    it = fixture_item("yours, open, with a branch and labels")
    l = "a-brand-new-label"
    @test !(l in st.labels)
    n = W.withlabels(it, sort(vcat(it.labels, l)))
    # Everything else about it is the same object's contents, field for field.
    @test n.url == it.url && n.title == it.title && n.moved_at == it.moved_at && n.state == it.state
    @test n.labels == sort(vcat(it.labels, l)) && it.labels != n.labels
    @test W.replace_item!(st, n)
    @test st.all[findfirst(x -> x.url == it.url, st.all)].labels == n.labels
    # The pane that shows labels shows it, and the axis that filters by them
    # can offer it.
    @test occursin(l, unstyled(join(W.meta_lines(st, n, 50), "\n")))
    @test l in st.labels
    # Taking it off again is the same move.
    @test W.replace_item!(st, W.withlabels(n, it.labels))
    @test !occursin(l, unstyled(join(W.meta_lines(st, it, 50), "\n")))
    # And nothing is put back that was never here.
    @test !W.replace_item!(st, W.withlabels(
        W.Item(url = "nope", ref = "n#1", repo = "a/b", number = 1, title = "t"), [l]))
end

@testset "L lists the repository's labels, and nobody else's" begin
    # It listed the filter's axis: every label on every row of every repository.
    st = mkstate()
    ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
    it = fixture_item("yours, open, with a branch and labels")
    keepdir = W.CACHE_DIR[]; W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    try
        push!(st.labels, "some-other-repo's")
        # Off the cache here. Two of them no row carries; the item's first is
        # not among them - renamed within the hour - and is listed anyway,
        # since it is there to take off.
        W.cache_put(string("labels:", it.repo),
                    vcat("aa-unused", it.labels[2:end], "zz-unused"))
        W.label_action(st, ctrl, it)
        lv = pop!(ctrl.stack)
        @test lv isa W.ChooseView
        @test [o[2] for o in lv.options] == vcat(sort(it.labels), ["aa-unused", "zz-unused"])
        @test [startswith(o[1], "[x] ") for o in lv.options] ==
            vcat(trues(length(it.labels)), [false, false])
        @test any(occursin("↵ marks · ^s or ⌥↵ sends", String(r)) for r in W.render(lv, 80, 24))
        # An adopted branch has nothing on GitHub to label.
        W.label_action(st, ctrl, W.with(it; url = "local:a/b#topic"))
        @test length(ctrl.stack) == 1 && startswith(st.status, "nothing to L on")
    finally
        W.CACHE_DIR[] = keepdir
    end
end

@testset "enter marks boxes, and ^s sends them together" begin
    # Labels, assignees and reviewers are boxes, and a set of them is decided a
    # row at a time and sent once: `↵` stages a flip and stays put, `^s` hands
    # every staged one over, and escape forgets them all.
    ctrl = W.Controller(); ctrl.running = true
    mk(got) = W.ChooseView("t", "", Tuple{String,Any}[("a b", "a b"), ("c", "c"), ("d", "d"), ("other", :other)],
                           v -> push!(got, (:pick, v));
                           marks = Union{Nothing,Bool}[true, false, false, nothing],
                           onmarks = vs -> push!(got, (:marks, vs)))
    got = Any[]
    v = mk(got)
    @test [String(o[1]) for o in v.options] == ["[x] a b", "[ ] c", "[ ] d", "    other"]
    # Nothing staged: `^s` is the one row under the cursor, and `⌥↵` is `^s`.
    @test W.handle!(v, W.C_S, ctrl) === :pop
    @test W.handle!(v, W.K_ALT | 13, ctrl) === :pop
    @test got == [(:pick, "a b"), (:pick, "a b")]
    empty!(got); v = mk(got)
    # The cursor stays on the row it marked, so twice is none.
    @test W.handle!(v, 13, ctrl) === :ok
    @test String(v.options[1][1]) == "[-] a b" && v.sel == 1
    W.handle!(v, 13, ctrl)
    @test String(v.options[1][1]) == "[x] a b" && v.sel == 1 && !any(v.staged)
    W.handle!(v, 13, ctrl); W.handle!(v, TermInput.K_DOWN, ctrl); W.handle!(v, 13, ctrl)
    @test String(v.options[2][1]) == "[+] c" && isempty(got)
    # The row that is no box takes no mark, and does not close the list over
    # the ones there are; with none it is picked.
    W.select!(v, 4)
    @test W.handle!(v, 13, ctrl) === :ok && isempty(got) && !isempty(v.status)
    @test String(v.options[4][1]) == "    other"
    # A space is the query's, which still finds a marked row by what it says.
    W.query!(v, "a")
    W.handle!(v, Int(' '), ctrl); W.handle!(v, Int('b'), ctrl)
    @test W.query(v) == "a b" && [o[2] for o in W.shown(v)] == ["a b"]
    # Nothing under the cursor is nothing to mark, and what is marked is sent
    # whatever the query shows.
    W.query!(v, "zz")
    @test W.handle!(v, 13, ctrl) === :ok
    @test W.handle!(v, W.C_S, ctrl) === :pop
    @test got == [(:marks, Any["a b", "c"])]
    empty!(got); v = mk(got); W.select!(v, 4)
    @test W.handle!(v, 13, ctrl) === :pop && got == [(:pick, :other)]
    # Escape writes nothing.
    empty!(got); v = mk(got)
    W.handle!(v, 13, ctrl)
    @test W.handle!(v, 27, ctrl) === :pop && isempty(got)
end

@testset "an item nobody's lane returns" begin
    # A url is not a query, so an issue in a repo nobody watches that does not
    # mention you matches no lane by construction. Importing is the manual way
    # in, and from there it is an ordinary item.
    u(x) = W.item_url(x)
    @test u("https://github.com/JuliaLang/julia/pull/62802/files#issuecomment-1") ==
          "https://github.com/JuliaLang/julia/pull/62802"
    @test u("github.com/o/r/issues/7") == "https://github.com/o/r/issues/7"
    @test u("https://github.com/o/r/pulls/7?w=1") == "https://github.com/o/r/pull/7"
    # Not an issue and not a pull request, so not something this can hold.
    @test u("https://github.com/o/r/discussions/3") === nothing
    @test u("https://github.com/o/r") === nothing
    @test u("nonsense") === nothing
    # The url is a literal in a GraphQL query, so what is not matched is not
    # trimmed - it is refused.
    @test u("https://github.com/o/r\"){x}/issues/1") === nothing

    # Its own lane, because no search claimed it, and nothing invents a fact
    # about it: not in the pile, owing nothing, tracked loosely since it is not
    # yours.
    cfg = W.config()
    r = Dict{String,Any}("lane" => "imported", "type" => "Issue", "state" => "OPEN",
                         "labels" => String[], "mine" => false,
                         "updated" => "2026-09-01T00:00:00Z")
    W.apply_state!(r, Dict{String,Any}(), cfg, W.utcnow())
    @test !W.in_pile(r) && r["track"] == "loose"
    @test all(isempty(r[k]) for k in ("reply", "edits", "ready", "review"))
    @test r["lane"] == "imported"          # and the lane is the row's own axis

    before = read(W.localfile(), String)
    try
        st = mkstate()
        ctrl = W.Controller(); ctrl.running = true
        at = W.utcnow()
        @test isempty(W.imported_urls())
        # Nothing is written for a url that is not one.
        @test occursin("not the url", W.import_url!(st, "not a url", at))
        @test isempty(W.imported_urls())

        # The row that is not an item. It leads the drawn list, and the cursor
        # is allowed one place above item 1 to reach it - which is what keeps
        # it out of st.items, and out of every filter, sort and count.
        r = mkstate()
        @test r.sel == 1                            # a list with work opens on work
        drawn() = unstyled(frame(r, 160, 40))
        @test occursin("import an item by url", drawn())
        W.handle!(r, Int('k'), ctrl)
        @test r.sel == 0
        W.handle!(r, Int('k'), ctrl)
        @test r.sel == 0                            # and there is nothing above it
        # Its own text in the pane beside it, rather than the item it came from.
        @test occursin("a url is not a query", drawn())
        @test !occursin(r.items[1].title, drawn())
        # Every per-item key is inert here: this row is not an item.
        r.status = ""
        for k in (Int('x'), Int('s'), Int('e'), Int('d'), Int('h'), Int('L'))
            @test W.handle!(r, k, ctrl) === :ok
        end
        @test isempty(r.status) && r.sel == 0
        # `↵` does the one thing it is for; on an item it hands over to the
        # pane beside it, as it always did.
        @test W.handle!(r, 13, ctrl) === :ok
        @test last(ctrl.stack) isa W.PromptView
        pop!(ctrl.stack)
        @test r.focus === :list
        W.handle!(r, Int('j'), ctrl)
        @test r.sel == 1
        W.handle!(r, 13, ctrl)
        @test r.focus === :detail && isempty(ctrl.stack)
        # `g` is the top of the *list*; the row above the top is asked for.
        r.focus = :list
        W.handle!(r, Int('G'), ctrl); W.handle!(r, Int('g'), ctrl)
        @test r.sel == 1

        # Both import paths land the thing unread, and importing what is
        # already carried is the common case rather than the odd one: an old
        # issue in a repo that is tracked anyway, a pull request of yours in one
        # that is not. No second row, no second request, and unread either way.
        keepi = W.FETCHED[]
        W.FETCHED[] = joinpath(mktempdir(), "fetched.json")
        try
            here = st.all[1]
            n0 = length(st.all)
            W.set_done_mark(here.url, W.stamp(at), "cafe")  # read, at a head
            prevread = W.done_at(here.url)
            msg = W.import_url!(st, here.url, at)
            @test occursin("already here", msg) && occursin(here.ref, msg)
            @test length(st.all) == n0                      # not twice
            @test W.done_at(here.url) === nothing           # unread again
            @test W.done_head(here.url) === nothing         # both halves go
            @test haskey(W.Events.load_inbox()["items"], here.url)
            @test W.get_field(here.url, "imported") == string(W.Date(at))
            # And the undo takes back all three writes an import makes: the
            # line in state.toml, the row in the inbox, and the done stamp that
            # was cleared to put it in the unread lane. The row is the one that
            # outlived the undo before - nothing would ever have cleared it,
            # since the repo an import is made for is by definition one no poll
            # covers - and rust#1 sat in the lane for a week because of it.
            # Not a row in `st.all` it never added, which is the other sense.
            W.handle!(st, Int('z'), ctrl)
            @test length(st.all) == n0
            @test W.get_field(here.url, "imported") === nothing
            @test !haskey(W.Events.load_inbox()["items"], here.url)
            @test W.done_at(here.url) == prevread
            # And the head with it: the rule back in the thread and `p` still
            # with nothing to compare against was the two halves out of step.
            @test W.done_head(here.url) == "cafe"
            # `Z` makes the import again, head and all.
            W.handle!(st, Int('Z'), ctrl)
            @test W.done_at(here.url) === nothing && W.done_head(here.url) === nothing
            W.handle!(st, Int('z'), ctrl)
            @test W.done_at(here.url) == prevread && W.done_head(here.url) == "cafe"

            # A row a *poll* wrote is not an import's to remove. Importing
            # something already in the inbox leaves the richer entry alone -
            # `overwrite = false` - and so does taking that import back.
            poll = st.all[2]
            W.Events.inbox_add!([W.inbox_row(poll, at)])
            W.set_done(poll.url, W.stamp(at))
            W.import_url!(st, poll.url, at)
            @test W.done_at(poll.url) === nothing        # it went unread
            W.handle!(st, Int('z'), ctrl)
            @test haskey(W.Events.load_inbox()["items"], poll.url)
            @test W.done_at(poll.url) == W.stamp(at)
        finally
            W.FETCHED[] = keepi
        end

        # `I` is not a key about the selected item: an empty list is where the
        # first import gets made, and every per-item key is dropped there.
        empty_ = mkstate(); empty!(empty_.items)
        @test W.handle!(empty_, Int('I'), ctrl) === :ok
        @test last(ctrl.stack) isa W.PromptView
        @test occursin("events poller", last(ctrl.stack).note)
        pop!(ctrl.stack)
        # The filter pane owns its own keys, the way it does for `z`.
        empty_.lmode = :filters
        W.handle!(empty_, Int('I'), ctrl)
        @test isempty(ctrl.stack)

        url = "https://github.com/rust-lang/rust/issues/1"
        msg = W.import_url!(st, url * "#issuecomment-99", at)
        if occursin("could not import", msg)
            @info "no network; skipping the import itself"
        else
            # Followed from now on, and said to be outside the events lane -
            # which is the one thing an import cannot have, since its repo is
            # not one of the watched ones.
            @test occursin("imported", msg) && occursin("events lane", msg)
            @test W.imported_urls() == [url]
            @test W.get_field(url, "imported") == string(W.Date(at))
            it = st.all[findfirst(x -> x.url == url, st.all)]
            @test it.repo == "rust-lang/rust" && it.number == 1 && !it.is_pr
            @test !isempty(it.title)
            @test st.items[st.sel].url == url          # and it goes to it
            @test W.seen_of(it, W.Marks(st)) === :unread   # and lands unread
            # A second import of the same thing is not a second row, and says
            # what it did do: put it back in front of you.
            n0 = length(st.all)
            @test occursin("already here", W.import_url!(st, url, at))
            @test length(st.all) == n0
            # `z` takes back what each one did, and no more. The second import
            # added no row, so undoing it removes none.
            W.handle!(st, Int('z'), ctrl)
            @test isempty(W.imported_urls())
            @test findfirst(x -> x.url == url, st.all) !== nothing
            # The first one did, so undoing that one does.
            W.handle!(st, Int('z'), ctrl)
            @test findfirst(x -> x.url == url, st.all) === nothing
        end
        # An adopted branch is not an import, however alike the two look.
        W.set_fields(W.localurl("o/r", "br"), ["imported" => "2026-09-02"])
        @test isempty(W.imported_urls())
        # And nothing is fetched for what is already here.
        @test isempty(W.imported_items(Set(x.url for x in st.all)))
    finally
        write(W.localfile(), before)
    end
end

@testset "a stale entry goes up while it is re-read" begin
    # Two thresholds rather than one: a browser that opens should not be a
    # browser that waits, and what was on the page ten minutes ago is a better
    # answer than a spinner. Past the second one it is not, and the fetch blocks.
    keepdir = W.CACHE_DIR[]
    W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    keepttl, keepkeep = W.CACHE_FRESH[], W.CACHE_KEEP[]
    try
        W.cache_put("a", "v")
        @test W.cache_get("a", 60.0)[1] == "v"
        @test W.cache_get("a", -1.0) === nothing              # one number: a miss
        h = W.cache_get("a", -1.0; keep_s = 60.0)             # two: old, still shown
        @test h !== nothing && h[1] == "v" && h[2] >= 0
        @test W.cache_get("a", -1.0; keep_s = -1.0) === nothing   # past both

        # The sweep only ever collects what nothing would have shown.
        @test W.CACHE_SWEEP[] > W.CACHE_KEEP[]
        W.cache_put("b", "w")
        @test W.cache_clear(; older_than = 3600.0) == 0
        @test W.cache_clear(; older_than = 0.0) == 2
        @test W.cache_get("a", 60.0) === nothing

        # A thread out of date but worth showing goes up marked stale, which is
        # what arms the re-read; inside the TTL nothing is marked at all.
        it = W.Item(url = "https://github.com/o/r/pull/1", ref = "r#1", repo = "o/r",
                    number = 1, title = "t")
        W.cache_put("thread:" * it.url,
                    (body = Dict("user" => Dict("login" => "a"), "body" => "hello",
                                 "html_url" => it.url),
                     comments = []))
        W.CACHE_FRESH[] = -1.0
        ns = W.comment_nodes(it, W.utcnow())
        @test get(ns[1].meta, "stale", false) === true
        @test occursin("hello", ns[1].raw)
        W.CACHE_FRESH[] = 600.0
        @test get(W.comment_nodes(it, W.utcnow())[1].meta, "stale", false) === false
    finally
        W.CACHE_FRESH[], W.CACHE_KEEP[] = keepttl, keepkeep
        W.CACHE_DIR[] = keepdir
    end

    # The debounce is a second of the item actually being on screen: holding `j`
    # down passes twenty stale entries and must not fire twenty requests.
    st = mkstate()
    n = W.Node("cached", "body", :plain, true); n.meta["stale"] = true
    st.nodes = [n]; st.loaded = "u:comments"; st.pendkey = ""; st.wake = nothing
    @test W.arm_refresh!(st, 100.0)
    @test st.refreshkey == "u:comments" && st.refreshat == 100.0 + W.REFRESH_AFTER[]
    @test !W.due_refresh!(st, 100.0)                  # not yet
    @test st.refreshkey == "u:comments"
    # By the time the timer fires the selection may have moved, and the re-read
    # belongs to whatever is on screen then rather than to what armed it.
    st.loaded = "other:comments"
    @test !W.due_refresh!(st, 200.0)
    @test isempty(st.refreshkey)
    # A load already in flight is not something to race.
    st.loaded = "u:comments"
    W.arm_refresh!(st, 100.0)
    st.pendkey = "u:comments"
    @test !W.due_refresh!(st, 200.0) && isempty(st.refreshkey)
    # And a fresh entry arms nothing at all.
    st.nodes = [W.Node("fresh", "b", :plain, true)]
    @test !W.arm_refresh!(st, 100.0)
    # Nor is anything re-read that is not what is loaded.
    st.pendkey = ""; st.loaded = "nothing-like-this"
    @test !W.refresh_nodes!(st)

    # What lands from a refresh keeps the reader's place; what lands from a load
    # they asked for goes back to the top.
    st2 = mkstate()
    st2.nodes = [W.Node("cached", "b", :plain, true)]
    st2.nrow = 5; st2.ntop = 3
    fin(t) = (wait(t); t)
    st2.quiet = true; st2.pendkey = "k"
    st2.pending = fin(@async [W.failednode("could not load thread", "boom")])
    @test W.collect_pending!(st2)
    @test st2.nodes[1].header == "cached"          # the cached copy stayed up
    @test st2.nrow == 5 && st2.ntop == 3
    # Said on the pane's border, beside when the copy on screen was read.
    @test st2.reloadfailed
    st2.quiet = true; st2.pendkey = "k"
    st2.pending = fin(@async [W.Node("re-read", "b", :plain, true)])
    @test W.collect_pending!(st2)
    @test st2.nodes[1].header == "re-read" && st2.nrow == 5 && st2.ntop == 3
    @test !st2.reloadfailed && st2.loadedat > 0
    st2.quiet = false; st2.pendkey = "k"
    st2.pending = fin(@async [W.Node("asked for", "b", :plain, true)])
    @test W.collect_pending!(st2)
    @test st2.nodes[1].header == "asked for" && st2.nrow == 1 && st2.ntop == 1

    # A stale thread opened from the cache ends on a placeholder where the
    # re-read's news will land; the re-read replaces it, and one that fails
    # takes it away, since nothing more is coming.
    st4 = mkstate(); st4.wake = nothing
    thread4 = string(st4.items[1].url, ":comments")
    stalen() = (n = W.Node("cached", "b", :plain, true); n.meta["stale"] = true; n)
    st4.quiet = false; st4.pendkey = thread4
    st4.pending = fin(@async [stalen()])
    @test W.collect_pending!(st4)
    @test length(st4.nodes) == 2 && W.isrefreshing(st4.nodes[end])
    @test occursin("refreshing", st4.nodes[end].header)
    st4.quiet = true; st4.pendkey = thread4
    st4.pending = fin(@async [W.Node("re-read", "b", :plain, true)])
    @test W.collect_pending!(st4)
    @test !any(W.isrefreshing, st4.nodes)
    st4.quiet = false; st4.pendkey = thread4
    st4.pending = fin(@async [stalen()])
    @test W.collect_pending!(st4) && W.isrefreshing(st4.nodes[end])
    st4.quiet = true; st4.pendkey = thread4
    st4.pending = fin(@async [W.failednode("could not load thread", "boom")])
    @test W.collect_pending!(st4)
    @test st4.nodes[1].header == "cached" && !any(W.isrefreshing, st4.nodes)
    # Not on a fresh thread, nor on the diff, which says it on its border.
    st4.quiet = false; st4.pendkey = thread4
    st4.pending = fin(@async [W.Node("fresh", "b", :plain, true)])
    @test W.collect_pending!(st4) && length(st4.nodes) == 1
    st4.quiet = false; st4.pendkey = string(st4.items[1].url, ":diff")
    st4.pending = fin(@async [stalen()])
    @test W.collect_pending!(st4) && length(st4.nodes) == 1

    # ...to the top of it the first time. After that it goes back to wherever
    # the reader was, which is what `place` is: the line you were on, per item
    # and per mode, since a thread and a diff are two readings of one item.
    st3 = mkstate()
    st3.nodes = [W.Node("thread", "b", :plain, true)]
    thread = string(st3.items[1].url, ":comments")
    diff = string(st3.items[1].url, ":diff")
    st3.nkey = thread; st3.nrow = 40; st3.ntop = 35
    W.place!(st3, diff)
    @test st3.place[thread] == (40, 35)
    @test (st3.nrow, st3.ntop) == (1, 1)          # never been in the diff
    st3.nrow = 7; st3.ntop = 4
    W.place!(st3, thread)
    @test st3.place[diff] == (7, 4) && (st3.nrow, st3.ntop) == (40, 35)
    # An empty pane is not a place: between a fetch starting and its nodes
    # landing the frame clamps the cursor to the top, and remembering *that*
    # would lose the line the reader left.
    st3.nodes = W.Node[]; st3.nrow = 1; st3.ntop = 1
    W.place!(st3, diff)
    @test st3.place[thread] == (40, 35)
    # Which is why the load landing restores it a second time.
    st3.quiet = false; st3.pendkey = thread
    st3.pending = fin(@async [W.Node("thread", "b", :plain, true)])
    @test W.collect_pending!(st3)
    @test st3.nkey == thread && (st3.nrow, st3.ntop) == (40, 35)
end

@testset "an operation is measured from when it started" begin
    # There is no global clock any more. The instant is an argument, so a test
    # can hand in one that is obviously not now and see it come back out - the
    # thing a frozen global could never distinguish from a clock read halfway
    # through the work.
    then = W.DateTime(2000, 1, 2, 3, 4, 5)
    @test W.stamp(then) == "2000-01-02T03:04:05Z"
    @test startswith(W.now_isoformat(then), "2000-01-02T03:04:05")
    @test W.days_since("2000-01-01T03:04:05Z", then) == 1
    @test W.days_since("2000-01-03T03:04:05Z", then) == -1     # floors, so future is negative
    @test W.days_since(nothing, then) === nothing
    @test W.utcnow() > W.DateTime(2020)

    # A thread says what it showed you up to: the newest event in it, which
    # is a time GitHub wrote and not anything a clock here says - so `at` is
    # not in it, cold or warm, and a comment that arrived while the reads
    # were in flight is either on screen or newer than the stamp.
    st = mkstate()
    it = st.items[st.sel]
    seenat(x, at) = let ns = W.comment_nodes(x, at)
        i = findfirst(n -> haskey(n.meta, "seen_up_to"), ns)
        i === nothing ? nothing : ns[i].meta["seen_up_to"]
    end
    subject = nothing
    for x in first(st.items, 6)
        # Cold, so this is the path that actually talks to GitHub.
        rm(W._slot("thread:" * x.url); force = true)
        seenat(x, then) === nothing || (subject = x; break)
    end
    if subject === nothing
        @info "no thread could be fetched; skipping the seen-up-to check"
    else
        rm(W._slot("thread:" * subject.url); force = true)
        cold = seenat(subject, then)
        @test cold != "2000-01-02T03:04:05Z"
        @test W.ts(cold) !== nothing && W.ts(cold) <= W.utcnow() + W.Minute(1)
        @test cold >= subject.created
        # Warm, it is the same: the newest thing in the thread is the newest
        # thing in the thread.
        @test seenat(subject, W.DateTime(2030)) == cold
    end

    # And `e`'s fallback, for a thread carrying no fetch time at all: the
    # last movement on record, which is GitHub's time by construction.
    before = isfile(W.localfile()) ? read(W.localfile(), String) : ""
    try
        st.nodes = W.Node[]
        W.set_done(it.url, nothing); st.done = W.field_marks(W.load_marks(), "done")
        ctrl = W.Controller()
        W.handle!(st, Int('e'), ctrl, then)
        @test W.done_at(it.url) == W.moved_of(it)
        @test W.done_at(it.url) != "2000-01-02T03:04:05Z"
        # Left to itself a keystroke is its own operation, and the mark is the
        # same: it does not depend on the clock at all.
        W.handle!(st, Int('e'), ctrl)          # unread again
        W.handle!(st, Int('e'), ctrl)          # and read
        @test W.done_at(it.url) == W.moved_of(it)
    finally
        isempty(before) ? rm(W.localfile(); force = true) :
                          write(W.localfile(), before)
    end

    # A refresh measures its whole run against one instant, so it cannot
    # straddle midnight - which is what the global was for and what threading
    # keeps.
    r = Dict{String,Any}("head_at" => W.stamp(then - Dates.Day(3)),
                         "updated" => W.stamp(then - Dates.Day(9)))
    @test W.activity_age(r, then) == 3
    @test W.activity_age(r, then + Dates.Day(1)) == 4
end

@testset "an uncached item is not asked about until the cursor has stayed" begin
    # Holding `j` down passes twenty entries the poll just found, and a request
    # for each would spend the whole point of the cache on items nobody read.
    # A quarter of a second of the item being on screen is the difference. A
    # cached entry, current or stale, is never held: it costs no request.
    keepdir = W.CACHE_DIR[]
    W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    keepfresh = W.CACHE_FRESH[]
    try
        st = mkstate()
        it = st.items[st.sel]
        key = string(it.url, ":comments")
        st.loaded = ""; st.nodes = W.Node[]
        # Nothing cached: the pane empties and says so, the key is claimed, and
        # no fetch is in the air.
        W.load_nodes!(st)
        @test st.selurl == it.url && st.selat > 0
        @test st.pendkey == key && st.pending === nothing
        # On the pane's border, and not in the status, which is the keys'.
        @test W.pane_stamp(st, W.utcnow()) == "loading \u2026"
        @test !occursin("loading", st.status)
        @test W.holding(st, key)
        # Again, a moment later, still inside the dwell: nothing changes.
        W.load_nodes!(st)
        @test st.pending === nothing
        # And the metadata is held by the same dwell, saying "loading…" rather
        # than "—" meanwhile.
        W.load_meta!(st)
        @test isempty(st.metakey) && st.metapending === nothing
        @test W.meta_waiting(st, it)
        pr = W.Item(; url = it.url, ref = it.ref, repo = it.repo, number = it.number,
                      title = it.title, is_pr = true, state = "OPEN")
        said = unstyled(join(W.meta_lines(st, pr, 60), "\n"))
        @test occursin("loading", said) && !occursin("—", said)
        # Past the dwell, both start. `sleep` rather than a clock passed in,
        # because `load_nodes!` reads the clock itself: the debounce is measured
        # against when the cursor landed, which is what `selat` records.
        st.selat -= W.LOAD_AFTER[]
        W.load_nodes!(st); W.load_meta!(st)
        @test st.pending !== nothing && st.pendkey == key
        @test st.metakey == it.url && st.metapending !== nothing
        # A stale entry goes up at once - held is for what has nothing to show.
        st2 = mkstate()
        it2 = st2.items[st2.sel]
        W.cache_put(W.thread_key(it2.url),
                    (body = Dict("user" => Dict("login" => "a"), "body" => "hello",
                                 "html_url" => it2.url), comments = []))
        W.CACHE_FRESH[] = -1.0
        st2.loaded = ""; st2.nodes = W.Node[]
        @test W.mode_cached(:comments, it2)
        W.load_nodes!(st2)
        @test st2.pending !== nothing
        # The wake is armed once per selection, not once per key while it waits.
        st3 = mkstate()
        st3.wake = W.Controller()
        st3.selurl = ""; st3.selat = 0.0
        @test W.held!(st3, false, 100.0) == false          # selat is long ago
        st3.selat = 100.0
        @test W.held!(st3, false, 100.0) && st3.heldat == 100.0
        @test W.held!(st3, false, 100.1) && st3.heldat == 100.0
        @test !W.held!(st3, true, 100.0)                   # cached: never held
        @test !W.held!(st3, false, 100.0 + W.LOAD_AFTER[])
    finally
        W.CACHE_FRESH[] = keepfresh
        W.CACHE_DIR[] = keepdir
    end
end

@testset "stale metadata is re-read under itself" begin
    # The reviewers and the checks go up from an old entry the way the thread
    # does, and are re-read behind after the same second on screen. What lands
    # replaces them in place; what fails leaves them.
    keepdir = W.CACHE_DIR[]
    W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    keepfresh = W.CACHE_FRESH[]
    try
        st = mkstate()
        it = st.items[st.sel]
        st.selurl = it.url; st.selat = 0.0
        st.metakey = it.url
        # The bundle behind the row was asked for this selection already, or
        # the fixture row - which has none - would arm a re-read of its own
        # and the quiet read below would reach for the network.
        st.bundletried = it.url
        W.cache_put(W.Events.meta_key(it.url), Dict("x" => 1))
        # And the checks, which are the other half a pull request's metadata
        # is old by; which row is first depends on the order the list opens
        # in, and this is not a test of that.
        it.is_pr && W.cache_put(W.checks_key(it.repo, it.number), Dict("x" => 1))
        meta = W.Events.item_meta()
        fin(t) = (wait(t); t)
        # Current: lands, and nothing is armed.
        st.metapending = fin(@async (meta = meta, checks = nothing))
        @test W.collect_meta!(st)
        @test st.meta === meta && !st.metastale && isempty(st.refreshkey)
        # Old: lands, and the re-read is armed for a second from now.
        W.CACHE_FRESH[] = -1.0
        st.metapending = fin(@async (meta = meta, checks = nothing))
        @test W.collect_meta!(st)
        @test st.metastale && st.refreshat > 0
        # Not due yet; then due, and the re-read starts with the pane still up.
        @test !W.due_refresh!(st, st.refreshat - 0.5)
        @test st.metastale && st.metapending === nothing
        @test !W.due_refresh!(st, st.refreshat)
        @test !st.metastale && st.metapending !== nothing
        @test st.meta === meta                                # still on screen
        # A re-read that fails leaves what was there, and arms nothing: the
        # entry that failed to re-read is still old and would only fail again.
        st.metapending = fin(@async (meta = nothing, checks = nothing, err = "boom"))
        @test W.collect_meta!(st)
        @test st.meta === meta && !st.metastale
        # The cursor moving off it drops the arming.
        st.metastale = true; st.metakey = "elsewhere"
        @test !W.due_refresh!(st, st.refreshat + 5)
        @test !st.metastale

        # The merge answer: a conflict past the window is old like the rest and
        # is re-asked with it; a failed re-read of it leaves it up, and arms
        # nothing.
        st.metakey = it.url
        W.cache_put(W.Events.merge_key(it.url), Dict("mergeable" => "CONFLICTING"))
        ms = W.Events.merge_info(id = "x", oid = "o", state = "OPEN",
                                 mergeable = "CONFLICTING", status = "DIRTY",
                                 base = "master", commits = 1)
        st.mergepending = fin(@async ms)
        @test W.collect_meta!(st)
        @test st.merge === ms && st.metastale
        st.metastale = false
        st.mergepending = fin(@async nothing)
        @test W.collect_meta!(st)
        @test st.merge === ms && !st.metastale
        # The checks pane is the same entry the tally reads, and goes up stale
        # the same way - which is what arms its re-read, rather than the pane
        # pausing on a two-minute TTL.
        pr = W.Item(url = "https://github.com/o/r/pull/9", ref = "r#9", repo = "o/r",
                    number = 9, title = "t", is_pr = true)
        W.cache_put(W.checks_key("o/r", 9), (state = "SUCCESS", contexts = []))
        ns = W.check_nodes(pr)
        @test get(ns[1].meta, "stale", false) === true
        W.CACHE_FRESH[] = 600.0
        @test get(W.check_nodes(pr)[1].meta, "stale", false) === false
    finally
        W.CACHE_FRESH[] = keepfresh
        W.CACHE_DIR[] = keepdir
    end
end

@testset "the pane's metadata reads the same fresh as from the cache" begin
    # A fetch hands `_meta_shape` the lists as it built them - `Vector{String}`,
    # a vector of `OrderedDict`s - and the cache hands it parsed JSON, all
    # `Vector{Any}`. The readers take both, so a fresh fetch is not an empty
    # pane until the next launch reads it back.
    keepdir = W.CACHE_DIR[]
    W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    try
        v = W.OrderedDict{String,Any}(
            "requested" => ["alice"], "teams" => ["core"], "assignees" => ["bob"],
            "pending" => "", "fork" => "c/b", "default" => "master",
            "reviews" => [W.OrderedDict{String,Any}("login" => "carol", "state" => "APPROVED",
                                                    "at" => "2026-09-01T00:00:00Z",
                                                    "push" => false)])
        fresh = W.Events._meta_shape(v)
        @test fresh.requested == ["alice"] && fresh.teams == ["core"] && fresh.assignees == ["bob"]
        @test fresh.reviews == [(login = "carol", state = "APPROVED", at = "2026-09-01T00:00:00Z",
                                 push = false)]
        W.cache_put("meta", v)
        @test W.Events._meta_shape(W.cache_get("meta", 60.0)[1]) == fresh
    finally
        W.CACHE_DIR[] = keepdir
    end
end

@testset "a reviewer who cannot push is one more reviewer" begin
    rv(who, s, at; push = true) =
        Dict("id" => "PRR_$who", "author" => who === nothing ? nothing : Dict("login" => who),
             "state" => s, "submittedAt" => at, "authorCanPushToRepository" => push)
    # One a person, the last that took a side; a draft of yours is its id.
    revs, pending = W.Events.standing_reviews(
        [rv("bob", "APPROVED", "2026-09-01T00:00:00Z"), rv("bob", "COMMENTED", "2026-09-02T00:00:00Z"),
         rv("eve", "APPROVED", "2026-09-03T00:00:00Z"; push = false),
         rv(nothing, "COMMENTED", "2026-09-04T00:00:00Z"; push = false),
         rv("me", "PENDING", nothing)], "me")
    @test pending == "PRR_me"
    @test [(r.login, r.state, r.push) for r in revs] ==
          [("bob", "APPROVED", true), ("eve", "APPROVED", false), ("?", "COMMENTED", false)]
    # The pane lists them under a line of their own, as GitHub folds them; the
    # author's own replies are nobody's review and stay where they were.
    st = mkstate()
    pr = W.Item(url = "https://github.com/o/r/pull/9", ref = "r#9", repo = "o/r", number = 9,
                title = "t", is_pr = true, state = "OPEN", author = "zed")
    said(revs) = begin
        st.metakey = pr.url; st.meta = W.Events.item_meta(reviews = revs)
        ls = unstyled.(W.meta_lines(st, pr, 60))
        ls[(findfirst(startswith("reviews"), ls) + 1):(findfirst(==("checks"), ls) - 2)]
    end
    own = (login = "zed", state = "COMMENTED", at = "2026-09-01T00:00:00Z", push = false)
    ls = said([revs[2], own, revs[1]])
    @test [first(split(strip(l, [' ', '✓', '·']))) for l in ls] == ["zed", "bob", "+", "eve"]
    @test strip(ls[3]) == "+ 1 more reviewer"
    @test strip(said(revs)[2]) == "+ 2 more reviewers"
    @test !any(occursin("more reviewer"), said(revs[1:1]))
    # An entry from before it was asked is everybody counting, until re-read.
    @test W.Events._meta_shape(Dict("reviews" => [Dict("login" => "eve")])).reviews[1].push
end

@testset "a build's jobs read the same fresh as from the cache" begin
    # `bk_jobs` writes what it fetched to the cache, and a hit reads it back as
    # parsed JSON; both come out as `BkJob`s. An entry from before `exit`
    # could be null said `""` for a job that had not exited.
    keepdir = W.CACHE_DIR[]
    W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    try
        b = (org = "o", pipeline = "p", build = "7")
        jobs = [W.BkJob("tests", "failed", 1, "a"), W.BkJob("docs", "passed", 0, "b"),
                W.BkJob("deploy", "canceled", nothing, "c")]
        push!(jobs, W.BkJob("maybe", "finished", 1, "e", "Allow Fail", true))
        W.cache_put("bkjobs:o/p/7",
                    [(name = j.name, state = j.state, exit = j.exit, id = j.id,
                      group = j.group, soft = j.soft) for j in jobs])
        @test W.bk_jobs(b) == jobs
        @test W.bk_failed(W.bk_jobs(b)) == jobs[[1, 4]]
        W.cache_put("bkjobs:o/p/7", [(name = "old", state = "running", exit = "", id = "d")])
        @test W.bk_jobs(b) == [W.BkJob("old", "running", nothing, "d")]
        @test isempty(W.bk_failed(W.bk_jobs(b)))
    finally
        W.CACHE_DIR[] = keepdir
    end
end

@testset "the checks are sorted by verdict, and each is said once" begin
    chk(name, state; url = "", group = "", event = "") =
        (name = name, state = state, url = url, group = group, event = event)
    build = "https://buildkite.com/o/p/builds/7"
    gha(wf, name, state; event = "pull_request", url = "") =
        chk(name, state; group = wf, event = event, url = url)
    heads(ns) = [string("  "^n.depth, unstyled(n.header)) for n in ns]

    # The build's own status goes where a part of it says the same, and stays
    # where it is the only one saying it.
    whole(s) = chk("buildkite/p", s; url = build)
    part(n, s) = chk(n, s; url = string(build, "#", n))
    names(cs) = [x.name for x in W.distinct_checks(W.CheckContext[cs...])]
    @test names([whole("FAILURE"), part("Test", "FAILURE"), part("Build", "SUCCESS")]) ==
          ["Test", "Build"]
    @test names([whole("PENDING"), part("Launch", "SUCCESS")]) == ["buildkite/p", "Launch"]
    @test names([whole("FAILURE"), chk("other", "FAILURE")]) == ["buildkite/p", "other"]
    # A workflow run twice is one check where the runs agree, the last of them;
    # both where they do not, or where they ran for different events.
    @test [x.url for x in W.distinct_checks(W.CheckContext[
              gha("Labels", "check", "SUCCESS"; url = "1"),
              gha("Labels", "check", "SUCCESS"; url = "2"),
              gha("Labels", "check", "FAILURE"; url = "3"),
              gha("Labels", "check", "SUCCESS"; event = "push", url = "4")])] == ["2", "3", "4"]

    keepdir = W.CACHE_DIR[]
    W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    try
        pr = W.Item(url = "https://github.com/o/r/pull/9", ref = "r#9", repo = "o/r",
                    number = 9, title = "t", is_pr = true)
        show_(cs, jobs = []) = begin
            W.cache_put("bkjobs:o/p/7", jobs)
            W.cache_put(W.checks_key("o/r", 9), (state = "FAILURE", contexts = cs))
            W.check_nodes(pr)
        end
        job(name, exit, group; soft = false) =
            (name = name, state = "finished", exit = exit, id = "j-" * name, group = group,
             soft = soft)
        cs = [gha("CI", "win", "SUCCESS"), part("Build", "SUCCESS"), whole("FAILURE"),
              gha("CI", "mac", "IN_PROGRESS"), part("Test", "FAILURE"),
              gha("CI", "bsd", "TIMED_OUT"), gha("CI", "old", "SKIPPED"),
              gha("CI", "win", "SUCCESS"; event = "push")]
        ns = show_(cs, [job("linux", 1, "Test"), job("fine", 0, "Test"),
                        job("arm", 1, "Allow Fail"; soft = true)])
        # Each job under its own group, not the build's first; a group with no
        # status of its own has a row, dim, since its failure does not count.
        @test heads(ns) == [
            "✗ 2 failing",
            "  ✗ CI / bsd  timed out",
            "  ✗ p / Test",
            "    failed    linux  (exit 1)",
            "… 1 pending",
            "  … CI / mac  in progress",
            "✓ 3 passed",
            "  ✓ CI / win  (pull_request)",
            "  ✓ CI / win  (push)",
            "  ✓ p / Build",
            "· 2 skipped, soft failed",
            "  · CI / old  skipped",
            "  · p / Allow Fail  soft failed",
            "    soft fail arm  (exit 1)"]
        # What broke is open down to the job, and what passed is its count.
        seen = unique([r.node for r in W.rows(ns, 80)])
        @test 4 in seen && 7 in seen && !(8 in seen)
        j = ns[4]
        @test j.meta["job"] == "j-linux" && j.meta["url"] == build * "#j-linux" &&
              W.bk_key(j.meta["bk"]) == "o/p/7"
        # The metadata's tally counts the same list, in the same order.
        st = mkstate()
        st.metakey = pr.url; st.meta = W.Events.item_meta()
        st.checks = W.check_contexts("o/r", 9)
        ls = unstyled.(W.meta_lines(st, pr, 60))
        @test strip(ls[findfirst(==("checks"), ls) + 1]) == "✗ 2  … 1  ✓ 3  · 1"
        # A build with no status per group: its own row has the jobs.
        ns = show_([whole("FAILURE")], [job("linux", 1, "Test")])
        @test heads(ns) == ["✗ 1 failing", "  ✗ buildkite/p", "    failed    linux  (exit 1)"]
        # Nothing but passes is what there is to read, so it is open.
        ns = show_([gha("CI", "win", "SUCCESS")])
        @test heads(ns) == ["✓ 1 passed", "  ✓ CI / win"] && ns[1].open
        # An entry from before the workflow was asked for still reads.
        ns = show_([(name = "win", state = "SUCCESS", url = "")])
        @test heads(ns) == ["✓ 1 passed", "  ✓ win"]
        @test heads(show_([])) == ["no checks reported"]
    finally
        W.CACHE_DIR[] = keepdir
    end
end

@testset "the branch is on the pane, in the form git takes" begin
    st = mkstate()
    row(l) = something(findfirst(x -> startswith(x, "branch"), l), 0)
    says(it) = (ls = unstyled.(W.meta_lines(st, it, 60)); i = row(ls); i == 0 ? "" : ls[i])
    pr = W.Item(url = "https://example.invalid/pr/1", ref = "a#1", repo = "a/b", number = 1,
                title = "t", is_pr = true, branch = "jn/fix", base = "master")
    # The lanes' half alone: the branch and where it is going.
    @test says(pr) == "branch    jn/fix → master"
    # With the metadata fetched, a head in a fork is named `owner/repo:branch`,
    # which is what `gh pr checkout` and a `git fetch` would be told.
    st.metakey = pr.url
    st.meta = W.Events.item_meta(fork = "c/b")
    @test says(pr) == "branch    c/b:jn/fix → master"
    # A head in the same repository says nothing about where; a meta built
    # before the field existed - a cache hit from then - is the same.
    st.meta = W.Events.item_meta(fork = "")
    @test says(pr) == "branch    jn/fix → master"
    st.meta = W.Events.item_meta()
    @test says(pr) == "branch    jn/fix → master"
    # A base that is not the repository's default branch is said, and coloured
    # as a thing waiting: it is where the change will not land.
    st.meta = W.Events.item_meta(default = "master")
    @test says(pr) == "branch    jn/fix → master"
    v1 = W.Item(url = pr.url, ref = "a#1", repo = "a/b", number = 1, title = "t",
                is_pr = true, branch = "jn/fix", base = "v1.x")
    @test says(v1) == "branch    jn/fix → v1.x  not master"
    raw = W.meta_lines(st, v1, 60)[row(unstyled.(W.meta_lines(st, v1, 60)))]
    @test ("v1.x" => W.THEME.waiting) in faces(raw)
    # Unknown - a cache entry from before the field, or no base repo - says
    # nothing rather than marking every base.
    st.meta = W.Events.item_meta(default = "")
    @test says(v1) == "branch    jn/fix → v1.x"
    # An adopted branch has one and no base; an issue has neither.
    @test says(W.Item(url = "local:a/b#wip", ref = "b#wip", repo = "a/b", number = 0,
                      title = "t", branch = "wip")) == "branch    wip"
    @test says(W.Item(url = "https://example.invalid/issues/2", ref = "a#2", repo = "a/b",
                      number = 2, title = "t")) == ""
    # The fork comes off the REST head, and only when it is not this repository.
    v = Dict{String,Any}("requested" => [], "teams" => [], "assignees" => [], "pending" => "",
                         "reviews" => [], "fork" => "c/b")
    @test W.Events._meta_shape(v).fork == "c/b"
    delete!(v, "fork")
    @test W.Events._meta_shape(v).fork == ""
    # So does the default branch, off `base.repo` of the same answer.
    @test W.Events._meta_shape(v).default == ""
    v["default"] = "main"
    @test W.Events._meta_shape(v).default == "main"
end

@testset "an adopted branch's panes do not ask GitHub" begin
    # A `local:` url is not a GitHub one, and splitting it as if it were was a
    # BoundsError in the thread pane. Nothing about the branch is on GitHub, so
    # every pane answers from here: the thread is the note, and the others say
    # what the row is rather than calling it an issue.
    wip = W.Item(url = "local:a/b#wip", ref = "b#wip", repo = "a/b", number = 0,
                 title = "t", is_pr = false, branch = "wip", note = "half done\n\nnext: tests")
    ns = W.comment_nodes(wip, W.utcnow())
    @test startswith(ns[1].header, "local branch wip")
    @test !get(ns[1].meta, "failed", false)
    @test ns[2].header == "your note" && occursin("half done", ns[2].raw)
    bare = W.Item(url = "local:a/b#wip", ref = "b#wip", repo = "a/b", number = 0,
                  title = "t", is_pr = false, branch = "wip")
    @test occursin("`v`", W.comment_nodes(bare, W.utcnow())[2].header)
    h = W.check_nodes(bare)[1].header
    @test occursin("local branch", h) && !occursin("issue", h)
    # `d` and `p` are the checkout's, and with none pinned they say so -
    # still without a request (`a/b` is nobody's repo).
    @test occursin("no checkout pinned", W.diff_nodes(bare)[1].header)
    @test !occursin("issue", W.pushed_nodes(bare)[1].header)
    @test occursin("issue", W.diff_nodes(W.Item(url = "https://example.invalid/issues/2",
                                                ref = "a#2", repo = "a/b", number = 2,
                                                title = "t", is_pr = false))[1].header)
end

@testset "the pane follows the cursor however it moved" begin
    # A dialog's answer moves the browser's cursor while the dialog is on top,
    # and no key of the browser's is about to finish. `settle_all!`, which the
    # controller runs after every event, reaches it underneath.
    st = mkstate()
    ctrl = W.Controller()
    push!(ctrl.stack, st)
    W.settle!(st)
    push!(ctrl.stack, W.ChooseView("t", "", Tuple{String,Any}[("a", 1)], _ -> nothing))
    st.sel = st.sel == 1 ? 2 : 1                 # what an answer does
    key = string(st.items[st.sel].url, ":", st.mode)
    @test st.pendkey != key
    @test W.settle_all!(ctrl)                    # the frame changed
    @test st.pendkey == key
    @test W.pane_stamp(st, W.utcnow()) == "loading \u2026"
    # And again is nothing: the loaders are idempotent.
    @test !W.settle_all!(ctrl)
    # A key the browser handles itself settles at the end of `handle!`,
    # whichever of its paths returned.
    pop!(ctrl.stack)
    W.handle!(st, Int('j'), ctrl)
    @test st.pendkey == string(st.items[st.sel].url, ":", st.mode)
end
