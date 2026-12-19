# Showing *what* changed, not just that something did: the done mark as a
# record of where you were, the rule the thread opens under, and the diff
# between the head you saw and the head now.

@testset "the done mark carries the head it was made at" begin
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    try
        u = "https://github.com/o/r/pull/1"
        @test W.done_at(u) === nothing && W.done_head(u) === nothing

        W.set_done_mark(u, "2026-09-01T00:00:00Z", "abc123")
        @test W.done_at(u) == "2026-09-01T00:00:00Z"
        @test W.done_head(u) == "abc123"

        # `wl done` over the whole lane knows when you looked and nothing about
        # what at, so it leaves the sha standing rather than writing a wrong one.
        W.mark_done([u], W.utcnow())
        @test W.done_head(u) == "abc123" && W.done_at(u) > "2026-09-01"

        # An item with no head to record - an issue, a row the poll wrote -
        # records none rather than a blank key that `p` would try to diff.
        W.set_done_mark(u, "2026-09-02T00:00:00Z", "")
        @test W.done_at(u) == "2026-09-02T00:00:00Z" && W.done_head(u) === nothing

        # Going unread forgets both halves: you are no longer anywhere in it.
        W.set_done_mark(u, "2026-09-03T00:00:00Z", "def456")
        @test W.mark_unread([u]) == 1
        @test W.done_at(u) === nothing && W.done_head(u) === nothing
        @test W.mark_unread([u]) == 0       # and says so the second time
    finally
        W.LOCAL[] = keep
    end
end

@testset "r records the head, and z puts back exactly what was there" begin
    ENV["COLUMNS"], ENV["LINES"] = "150", "40"
    ctrl = W.Controller()
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    try
        it = W.Item(url = "https://github.com/o/r/pull/7", ref = "r#7", repo = "o/r",
                    number = 7, title = "a pull request", head = "cafef00dcafef00d",
                    moved_at = "2026-09-01T00:00:00Z",
                    state = "OPEN")
        st = W.BState([it], "t")
        st.filters = W.everything(); W.refilter!(st)
        st.sel = findfirst(x -> x.url == it.url, st.items)
        # Both fetches suppressed: neither the thread nor the metadata of a
        # repository that does not exist is something to send `gh` after.
        st.loaded = string(it.url, ":", st.mode)
        st.metakey = it.url
        st.nodes = [W.Node("h", "b", :md, true)]
        st.nodes[1].meta["seen_up_to"] = "2026-09-05T00:00:00Z"

        W.handle!(st, Int('e'), ctrl)
        @test W.done_at(it.url) == "2026-09-05T00:00:00Z"
        @test W.done_head(it.url) == "cafef00dcafef00d"

        # Unread clears the sha with the stamp, and undo puts both back.
        W.handle!(st, Int('e'), ctrl)
        @test W.done_at(it.url) === nothing && W.done_head(it.url) === nothing
        W.handle!(st, Int('z'), ctrl)
        @test W.done_head(it.url) == "cafef00dcafef00d"
        W.handle!(st, Int('z'), ctrl)
        @test W.done_at(it.url) === nothing && W.done_head(it.url) === nothing

        # An item the lanes never gave a sha to records none and is otherwise
        # exactly as it was.
        plain = W.Item(url = "https://github.com/o/r/issues/8", ref = "r#8",
                       repo = "o/r", number = 8, title = "an issue", is_pr = false,
                       state = "OPEN")
        st2 = W.BState([plain], "t")
        st2.filters = W.everything(); W.refilter!(st2)
        st2.sel = findfirst(x -> x.url == plain.url, st2.items)
        st2.loaded = string(plain.url, ":", st2.mode)
        st2.metakey = plain.url
        W.handle!(st2, Int('e'), ctrl)
        @test W.done_at(plain.url) !== nothing && W.done_head(plain.url) === nothing
    finally
        W.LOCAL[] = keep
    end
end

@testset "the thread is one activity list with a rule in it" begin
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    try
        u = "https://github.com/o/r/pull/9"
        it = W.Item(url = u, ref = "r#9", repo = "o/r", number = 9,
                    title = "a pull request", head = "9999999999", state = "OPEN")
        cmt(id, who, when, body) = Dict{String,Any}(
            "id" => id, "user" => Dict{String,Any}("login" => who),
            "created_at" => when, "body" => body,
            "html_url" => string(u, "#issuecomment-", id))
        # Two commits between the first and second comments, and one after the
        # second: a run and a lone push, which is the whole of the grouping.
        # In the thread's own cache entry, because that is where they live -
        # one age for the whole of what the pane draws.
        W.cache_put("thread:" * u, (
            body = Dict{String,Any}("user" => Dict{String,Any}("login" => "ann"),
                                    "body" => "why this is here",
                                    "html_url" => u),
            comments = [cmt(1, "ann", "2026-09-01T10:00:00Z", "first"),
                        cmt(2, "bob", "2026-09-03T10:00:00Z", "second"),
                        cmt(3, "cat", "2026-09-05T10:00:00Z", "third")],
            commits = [
                Dict{String,Any}("oid" => "aaaaaaa1", "at" => "2026-09-02T09:00:00Z",
                                 "headline" => "first commit", "by" => "ann"),
                Dict{String,Any}("oid" => "aaaaaaa2", "at" => "2026-09-02T09:30:00Z",
                                 "headline" => "second commit", "by" => "ann"),
                Dict{String,Any}("oid" => "bbbbbbb1", "at" => "2026-09-04T09:00:00Z",
                                 "headline" => "after the review", "by" => "ann")]))

        ns = W.comment_nodes(it, W.utcnow())
        heads = [unstyled(n.header) for n in ns if n.depth == 0]
        # In the order they happened, pushes and comments alike.
        @test findfirst(h -> occursin("ann  2026-09-01", h), heads) <
              findfirst(h -> occursin("pushed 2 commits", h), heads) <
              findfirst(h -> occursin("bob  2026-09-03", h), heads) <
              findfirst(h -> occursin("pushed 1 commit", h), heads) <
              findfirst(h -> occursin("cat  2026-09-05", h), heads)
        # The run carries both shas, newest first, and nothing else does.
        pn = ns[findfirst(n -> occursin("pushed 2 commits", unstyled(n.header)), ns)]
        @test occursin("aaaaaaa2", pn.raw) && occursin("aaaaaaa1", pn.raw)
        @test findfirst("aaaaaaa2", pn.raw) < findfirst("aaaaaaa1", pn.raw)
        # Never read, so there is no rule: the whole thread is new and a rule
        # above the first line of it says nothing.
        @test !any(n -> get(n.meta, "newmark", false) === true, ns)
        # Every entry carries the time of what it heads - a comment's, a run's
        # last commit's - and the header itself only the date. How long ago is
        # `rows`' to say, against the clock the frame is drawn at, and it is
        # not on the node: an age kept there would be the age at the fetch.
        at_of(pat) = ns[findfirst(n -> occursin(pat, unstyled(n.header)), ns)].meta["at"]
        @test at_of("bob  2026-09-03") == "2026-09-03T10:00:00Z"
        @test at_of("pushed 2 commits") == "2026-09-02T09:30:00Z"
        @test !any(n -> occursin("ago", unstyled(n.header)), ns)
        clock = W.ts("2026-09-06T10:00:00Z")
        heads_at(at) = [unstyled(r.text) for r in W.rows(ns, 100; at = at) if r.header]
        drawn = heads_at(clock)
        @test any(h -> occursin("bob  2026-09-03", h) && occursin(" 3d ago ", h), drawn)
        @test any(h -> occursin("pushed 2 commits", h) && occursin(" 4d ago ", h), drawn)
        @test any(h -> occursin("cat  2026-09-05", h) && occursin(" 1d ago ", h), drawn)
        # A week on, the same nodes say a week more; and asked without a clock,
        # as every caller that only counts rows does, nothing at all - and the
        # same number of rows either way.
        @test any(h -> occursin("bob  2026-09-03", h) && occursin(" 10d ago ", h),
                  heads_at(clock + W.Day(7)))
        @test !any(h -> occursin("ago", h), heads_at(nothing))
        @test length(W.rows(ns, 100; at = clock)) == length(W.rows(ns, 100))
        # Where the words fill the pane, the date stands alone - the header is
        # not wrapped to make room for a decoration.
        narrow = W.rows(ns, 24; at = clock)
        @test length(narrow) == length(W.rows(ns, 24))

        # Read up to the second comment, and the rule lands above what came
        # after it - the push included, which is the point of one list.
        W.set_done_mark(u, "2026-09-03T12:00:00Z", "9999999999")
        ns = W.comment_nodes(it, W.utcnow())
        i = findfirst(n -> get(n.meta, "newmark", false) === true, ns)
        @test i !== nothing
        @test occursin("new since you last looked", unstyled(ns[i].header))
        @test occursin("2 entries", unstyled(ns[i].header))
        before = [unstyled(n.header) for n in ns[1:i-1]]
        after = [unstyled(n.header) for n in ns[i+1:end]]
        @test any(h -> occursin("bob  2026-09-03", h), before)
        @test any(h -> occursin("pushed 1 commit", h), after)
        @test any(h -> occursin("cat  2026-09-05", h), after)
        @test !any(h -> occursin("bob  2026-09-03", h), after)

        # Your own entries after the stamp are not what is new: read up to
        # the second comment as ann, whose push follows it, and the rule waits
        # for cat's comment. Only your own since the stamp, and there is none.
        keeplogin = W.LOGIN[]
        try
            W.LOGIN[] = "ann"
            ns = W.comment_nodes(it, W.utcnow())
            i = findfirst(n -> get(n.meta, "newmark", false) === true, ns)
            @test i !== nothing && occursin("1 entry", unstyled(ns[i].header))
            @test occursin("cat  2026-09-05", unstyled(ns[i + 1].header))
            W.LOGIN[] = "cat"
            W.set_done_mark(u, "2026-09-04T12:00:00Z", "9999999999")
            @test !any(n -> get(n.meta, "newmark", false) === true,
                       W.comment_nodes(it, W.utcnow()))
        finally
            W.LOGIN[] = keeplogin
        end

        # And a thread read past the end of it has no rule either.
        W.set_done_mark(u, "2026-09-09T00:00:00Z", "9999999999")
        @test !any(n -> get(n.meta, "newmark", false) === true,
                   W.comment_nodes(it, W.utcnow()))

        # A snooze stamps the seen bit and its wake takes the stamp away, which
        # left no rule at all. Now the look is the stamp the snooze wrote over,
        # and the snooze has a rule of its own below it: read on the 2nd,
        # snoozed on the 3rd, woken.
        rules(ns) = [(unstyled(n.header), unstyled(ns[j + 1].header))
                     for (j, n) in enumerate(ns) if get(n.meta, "newmark", false) === true]
        W.set_blocks!([u => W.snooze_stamps("2026-09-02T00:00:00Z", "2026-09-03T12:00:00Z")])
        W.set_done(u, "")
        rs = rules(W.comment_nodes(it, W.utcnow()))
        @test length(rs) == 2
        @test occursin("new since you last looked  4 entries", rs[1][1])
        @test occursin("pushed 2 commits", rs[1][2])
        @test occursin("new since the snooze  2 entries", rs[2][1])
        @test occursin("pushed 1 commit", rs[2][2])
        # Before it woke the stamp is the snooze's own, and says the same.
        W.set_done(u, "2026-09-03T12:00:00Z")
        @test rules(W.comment_nodes(it, W.utcnow())) == rs
        # Where both fall on the same entry, one rule says both.
        W.set_blocks!([u => W.snooze_stamps("2026-09-02T00:00:00Z", "2026-09-02T01:00:00Z")])
        W.set_done(u, "")
        rs = rules(W.comment_nodes(it, W.utcnow()))
        @test length(rs) == 1 && occursin("you last looked, and the snooze", rs[1][1])
        # A look since the snooze is past it, and there is one rule again.
        W.set_done_mark(u, "2026-09-04T12:00:00Z", "9999999999")
        rs = rules(W.comment_nodes(it, W.utcnow()))
        @test length(rs) == 1 && occursin("new since you last looked  1 entry", rs[1][1])
        W.set_blocks!([u => ["snooze_done" => nothing, "snooze_read" => nothing]])

        # With no stamp, the floor of its source is where it was read up to -
        # the list reads it so, and a plain `e` that the floor covers writes no
        # stamp at all - so the rule is drawn from it. It used to read the
        # stamp alone, and a row read by construction had no rule.
        W.set_done(u, nothing)
        W.name_source!("o/r", "2026-09-03T12:00:00Z")
        backlog = W.Item(url = u, ref = "r#9", repo = "o/r", number = 9, lane = "backlog",
                         title = "a pull request", head = "9999999999", state = "OPEN")
        ns = W.comment_nodes(backlog, W.utcnow())
        i = findfirst(n -> get(n.meta, "newmark", false) === true, ns)
        @test i !== nothing && occursin("2 entries", unstyled(ns[i].header))
        # Unless it was opened past the floor, by somebody else: all of it is
        # new, the opening post drawn first included, and a rule under that
        # post said the post was read (libuv#5295). Opened by you, the rule
        # still waits for somebody else's entry.
        hit = W.cache_get("thread:" * u, 1e9)[1]
        body0 = Dict{String,Any}(String(k) => v for (k, v) in pairs(hit.body))
        opened(by) = W.cache_put("thread:" * u, (
            body = merge(body0, Dict{String,Any}("created_at" => "2026-09-04T00:00:00Z",
                                                 "user" => Dict{String,Any}("login" => by))),
            comments = hit.comments, commits = hit.commits))
        opened("bob")
        @test !any(n -> get(n.meta, "newmark", false) === true,
                   W.comment_nodes(backlog, W.utcnow()))
        keeplogin = W.LOGIN[]
        try
            W.LOGIN[] = "bob"
            @test any(n -> get(n.meta, "newmark", false) === true,
                      W.comment_nodes(backlog, W.utcnow()))
        finally
            W.LOGIN[] = keeplogin
        end
        opened(something(get(get(body0, "user", Dict()), "login", nothing), "ann"))
        # An empty stamp is unread said out loud, and the floor does not answer
        # over it: the whole thread is new.
        W.set_done(u, "")
        @test !any(n -> get(n.meta, "newmark", false) === true,
                   W.comment_nodes(backlog, W.utcnow()))

        # An entry written before the pushes were drawn in here still shows the
        # conversation, rather than being dropped for a field that is new.
        W.cache_put("thread:" * u, (
            body = Dict{String,Any}("user" => Dict{String,Any}("login" => "ann"),
                                    "body" => "why this is here", "html_url" => u),
            comments = [cmt(1, "ann", "2026-09-01T10:00:00Z", "first")]))
        ns = W.comment_nodes(it, W.utcnow())
        @test any(n -> occursin("ann  2026-09-01", unstyled(n.header)), ns)
        @test !any(n -> occursin("pushed", unstyled(n.header)), ns)
    finally
        W.LOCAL[] = keep
    end
end

@testset "what happened to the state is in the thread" begin
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    try
        u = "https://github.com/o/r/pull/9"
        it = W.Item(url = u, ref = "r#9", repo = "o/r", number = 9,
                    title = "a pull request", head = "9999999999", state = "MERGED")
        cmt(id, who, when, body) = Dict{String,Any}(
            "id" => id, "user" => Dict{String,Any}("login" => who),
            "created_at" => when, "body" => body,
            "html_url" => string(u, "#issuecomment-", id))
        ev(kind, who, when; more...) = merge(Dict{String,Any}(
            "kind" => kind, "at" => when, "by" => who),
            Dict{String,Any}(string(k) => v for (k, v) in more))
        # Closed with a comment the same second, reopened, then merged after
        # the last word: the thread used to end at "third" and read as open.
        W.cache_put("thread:" * u, (
            body = Dict{String,Any}("user" => Dict{String,Any}("login" => "ann"),
                                    "body" => "why this is here", "html_url" => u),
            comments = [cmt(1, "ann", "2026-09-01T10:00:00Z", "first"),
                        cmt(2, "bob", "2026-09-03T10:00:00Z", "closing, see r#11"),
                        cmt(3, "cat", "2026-09-05T10:00:00Z", "third")],
            commits = [Dict{String,Any}("oid" => "aaaaaaa1", "at" => "2026-09-02T09:00:00Z",
                                        "headline" => "first commit", "by" => "ann")],
            events = [ev("closed", "bob", "2026-09-03T10:00:00Z";
                         closer = "r#11", closer_url = "https://github.com/o/r/pull/11",
                         reason = "not planned"),
                      ev("reopened", "ann", "2026-09-04T08:00:00Z"),
                      ev("merged", "dan", "2026-09-06T12:00:00Z";
                         into = "master", oid = "fd4b58c")]))
        ns = W.comment_nodes(it, W.utcnow())
        heads = [unstyled(n.header) for n in ns if n.depth == 0]
        # In order among the comments and the push; the close after the
        # comment it was made with, the merge last of all.
        @test findfirst(h -> occursin("bob  2026-09-03", h), heads) <
              findfirst(h -> occursin("closed", h), heads) <
              findfirst(h -> occursin("reopened", h), heads) <
              findfirst(h -> occursin("cat  2026-09-05", h), heads) <
              findfirst(h -> occursin("merged", h), heads)
        closed = ns[findfirst(n -> occursin("closed", unstyled(n.header)), ns)]
        merged = ns[findfirst(n -> occursin("merged", unstyled(n.header)), ns)]
        # What closed it and why, where it went; who and when, as a comment
        # says them; and each in the state's own colour.
        @test occursin("by r#11", unstyled(closed.header)) &&
              occursin("as not planned", unstyled(closed.header))
        @test occursin("bob  2026-09-03 10:00", unstyled(closed.header))
        @test faceon(W.THEME.closed, closed.header)
        @test closed.meta["url"] == "https://github.com/o/r/pull/11"
        @test occursin("into master", unstyled(merged.header)) &&
              occursin("fd4b58c", unstyled(merged.header))
        @test faceon(W.THEME.merged, merged.header)
        @test merged.meta["url"] == u && merged.meta["at"] == "2026-09-06T12:00:00Z"
        # A header and nothing under it: open, it still says the whole thing,
        # since there is no body for the rest to be read off.
        @test isempty(merged.raw) && merged.open
        drawn = [unstyled(r.text) for r in W.rows(ns, 100; at = W.ts("2026-09-07T12:00:00Z"))]
        @test any(l -> occursin("merged", l) && occursin("into master", l) &&
                       occursin("1d ago", l), drawn)
        # A review among them: an approval with nothing said is a header
        # alone, one with words carries them the way a comment does.
        ok = W.review_node(ev("review", "eve", "2026-09-05T11:00:00Z"; state = "approved",
                              body = "", url = "https://github.com/o/r/pull/9#pullrequestreview-1"), u)
        @test length(ok) == 1 && isempty(ok[1].raw) && ok[1].open
        @test occursin("approved", unstyled(ok[1].header)) && occursin("eve", unstyled(ok[1].header))
        @test faceon(W.THEME.settled, ok[1].header)
        @test ok[1].meta["url"] == "https://github.com/o/r/pull/9#pullrequestreview-1"
        no = W.review_node(ev("review", "fay", "2026-09-05T11:00:00Z"; state = "changes_requested",
                              body = "please add a test", url = ""), u)
        @test occursin("changes requested", unstyled(no[1].header)) &&
              occursin("please add a test", unstyled(no[1].header))
        @test occursin("please add a test", no[1].raw) && no[1].meta["url"] == u
        @test faceon(W.THEME.blocked, no[1].header)
        # The merge is the newest thing shown, so it is what `e` reads up to.
        @test ns[1].meta["seen_up_to"] == "2026-09-06T12:00:00Z"
        # Read before the merge, and the rule lands above it alone.
        W.set_done_mark(u, "2026-09-05T12:00:00Z", "9999999999")
        ns = W.comment_nodes(it, W.utcnow())
        i = findfirst(n -> get(n.meta, "newmark", false) === true, ns)
        @test i !== nothing && occursin("1 entry", unstyled(ns[i].header))
        @test occursin("merged", unstyled(ns[i + 1].header))
    finally
        W.LOCAL[] = keep
    end
end

@testset "the timeline's state events, read off GitHub's answer" begin
    # Two real answers, 2026-09-18. A merged pull request is two events the
    # same second - `MergedEvent` and `ClosedEvent` - and reads as one here;
    # the close that a pull request did names it the way an item is named.
    pr = W.JSON.parse("""{"resource":{"commits":{"nodes":[{"commit":{"oid":"7b724d9cc6fd98817dd3638258233a1075e5d562","committedDate":"2026-09-03T14:31:16Z","messageHeadline":"rewrite prose","author":{"user":{"login":"vtjnash"},"name":"Jameson Nash"}}}]},"timelineItems":{"nodes":[{"__typename":"ReadyForReviewEvent","createdAt":"2026-07-24T19:39:27Z","actor":{"login":"vtjnash"}},{"__typename":"MergedEvent","createdAt":"2026-09-03T20:36:52Z","actor":{"login":"IanButterworth"},"mergeRefName":"master","commit":{"abbreviatedOid":"fd4b58c"}},{"__typename":"ClosedEvent","createdAt":"2026-09-03T20:36:52Z","actor":{"login":"IanButterworth"},"stateReason":"COMPLETED","closer":null}]}}}""")
    cms, evs = W.Events.activity_of(pr, "https://github.com/JuliaLang/julia/pull/62396")
    @test length(cms) == 1 && cms[1]["by"] == "vtjnash" && cms[1]["oid"] == "7b724d9cc6fd98817dd3638258233a1075e5d562"
    @test [e["kind"] for e in evs] == ["ready", "merged"]
    @test evs[2]["by"] == "IanButterworth" && evs[2]["into"] == "master" && evs[2]["oid"] == "fd4b58c"
    @test !haskey(evs[1], "into")

    issue = W.JSON.parse("""{"resource":{"timelineItems":{"nodes":[{"__typename":"ClosedEvent","createdAt":"2026-09-18T20:10:21Z","actor":{"login":"IanButterworth"},"stateReason":"COMPLETED","closer":{"__typename":"PullRequest","number":63266,"url":"https://github.com/JuliaLang/julia/pull/63266","repository":{"nameWithOwner":"JuliaLang/julia"}}}]}}}""")
    cms, evs = W.Events.activity_of(issue, "https://github.com/JuliaLang/julia/issues/63263")
    @test isempty(cms)
    @test length(evs) == 1 && evs[1]["kind"] == "closed"
    @test evs[1]["closer"] == "julia#63266"
    @test evs[1]["closer_url"] == "https://github.com/JuliaLang/julia/pull/63266"
    @test !haskey(evs[1], "reason")             # completed is the usual case, unsaid
    # From another repository the owner is kept, and a commit is its sha; a
    # reason other than completed is said in words.
    other = W.JSON.parse("""{"resource":{"timelineItems":{"nodes":[{"__typename":"ClosedEvent","createdAt":"2026-09-18T20:10:21Z","actor":{"login":"x"},"stateReason":"NOT_PLANNED","closer":{"__typename":"PullRequest","number":5,"url":"https://github.com/o/r/pull/5","repository":{"nameWithOwner":"o/r"}}},{"__typename":"ReopenedEvent","createdAt":"2026-09-19T00:00:00Z","actor":null},{"__typename":"ClosedEvent","createdAt":"2026-09-20T00:00:00Z","actor":{"login":"y"},"stateReason":"DUPLICATE","closer":{"__typename":"Commit","abbreviatedOid":"abc1234","url":"https://github.com/JuliaLang/julia/commit/abc1234"}}]}}}""")
    _, evs = W.Events.activity_of(other, "https://github.com/JuliaLang/julia/issues/1")
    @test [e["kind"] for e in evs] == ["closed", "reopened", "closed"]
    @test evs[1]["closer"] == "o/r#5" && evs[1]["reason"] == "not planned"
    @test evs[2]["by"] == ""
    @test evs[3]["closer"] == "abc1234" && evs[3]["reason"] == "duplicate"
    # Reviews are events too, from their own connection: libuv#5291, one
    # approval with no words and one with some. A comment review with no body
    # is only the wrapper for its line comments, and is left out.
    rv = W.JSON.parse("""{"resource":{"commits":{"nodes":[]},"timelineItems":{"nodes":[]},"reviews":{"nodes":[{"author":{"login":"vtjnash"},"state":"APPROVED","submittedAt":"2026-09-23T16:32:33Z","body":"","url":"https://github.com/libuv/libuv/pull/5291#pullrequestreview-1"},{"author":{"login":"x"},"state":"COMMENTED","submittedAt":"2026-09-23T17:00:00Z","body":"","url":"u"},{"author":{"login":"bnoordhuis"},"state":"APPROVED","submittedAt":"2026-09-23T19:58:02Z","body":"LGTM and doesn't really need a test","url":"https://github.com/libuv/libuv/pull/5291#pullrequestreview-2"}]}}}""")
    _, evs = W.Events.activity_of(rv, "https://github.com/libuv/libuv/pull/5291")
    @test [(e["kind"], e["by"], e["state"]) for e in evs] ==
          [("review", "vtjnash", "approved"), ("review", "bnoordhuis", "approved")]
    @test evs[2]["body"] == "LGTM and doesn't really need a test"
    @test evs[2]["url"] == "https://github.com/libuv/libuv/pull/5291#pullrequestreview-2"
    # Nothing at all - `resource` null, as for a url GitHub cannot find - is
    # two empty lists, not an error.
    @test W.Events.activity_of(W.JSON.parse("""{"resource":null}"""),
                                 "https://github.com/o/r/issues/1") == ([], [], Dict())
    # The size of the whole change rides along: a pull request's two counts,
    # and nothing for an issue, which has none.
    sized = W.JSON.parse("""{"resource":{"additions":120,"deletions":7,"commits":{"nodes":[]},"timelineItems":{"nodes":[]}}}""")
    @test W.Events.activity_of(sized, "https://github.com/o/r/pull/2")[3] ==
          Dict("additions" => 120, "deletions" => 7)
    @test isempty(W.Events.activity_of(issue, "https://github.com/JuliaLang/julia/issues/63263")[3])
end

@testset "a resolved conversation says so, and stays open" begin
    d = W.JSON.parse("""{"resource":{"reviewThreads":{"nodes":[
        {"isResolved":true,"comments":{"nodes":[{"databaseId":7},{"databaseId":8}]}},
        {"isResolved":false,"comments":{"nodes":[{"databaseId":9}]}}]}}}""")
    @test W.Events.resolved_ids(d) == [7, 8]
    @test isempty(W.Events.resolved_ids(W.JSON.parse("""{"resource":null}""")))   # an issue too
    rc(id) = Dict{String,Any}("id" => id, "user" => Dict{String,Any}("login" => "ann"),
                              "created_at" => "2026-09-01T10:00:00Z", "body" => "why not a tuple",
                              "path" => "src/a.jl", "line" => 3)
    cs = W.Events.mark_resolved!([rc(8), rc(9)], [7, 8])
    # As the pane reads it: out of the thread's cache entry.
    u = "https://github.com/o/r/pull/77"
    W.cache_put("thread:" * u, (body = Dict{String,Any}(), comments = cs))
    it = W.Item(url = u, ref = "r#77", repo = "o/r", number = 77, title = "t", state = "OPEN")
    ns = [n for n in W.comment_nodes(it, W.utcnow()) if haskey(n.meta, "comment_id")]
    @test length(ns) == 2 && all(n -> n.open, ns)
    @test startswith(unstyled(ns[1].header), "[resolved] ann  2026-09-01")
    @test startswith(unstyled(ns[1].meta["byline"]), "[resolved] ann  2026-09-01")
    @test startswith(ns[1].meta["src"], "[resolved] ann")
    @test startswith(unstyled(ns[2].header), "ann  2026-09-01")
    @test !occursin("resolved", unstyled(ns[2].meta["byline"]))
end

@testset "consecutive pushes are one entry" begin
    p(at) = (kind = :push, at = at,
             c = Dict{String,Any}("oid" => "x", "at" => at, "headline" => "h", "by" => "a"))
    c(at) = (kind = :comment, at = at, c = Dict{String,Any}("created_at" => at))
    g = W.group_pushes([p("1"), p("2"), c("3"), p("4"), c("5"), c("6"), p("7"), p("8")])
    @test [e.kind for e in g] == [:push, :comment, :push, :comment, :comment, :push]
    @test [length(e.c) for e in g if e.kind === :push] == [2, 1, 2]
    # A run is stamped at its last commit, so a push that is half new still
    # lands below the rule rather than straddling it.
    @test g[1].at == "2" && g[end].at == "8"
    @test isempty(W.group_pushes([]))

    # The whole list, as the browser draws it and `wl show` prints it: a
    # push before the first comment is outside the window and left out, a
    # state change before it is not; a push and a comment the same second
    # are push first, a comment and a close the same second comment first.
    cm(at) = Dict{String,Any}("oid" => "x", "at" => at, "headline" => "h", "by" => "a")
    st(at, k) = Dict{String,Any}("kind" => k, "at" => at, "by" => "b")
    evs = W.activity_list([Dict{String,Any}("created_at" => "3"), Dict{String,Any}("created_at" => "6")],
                          [cm("1"), cm("3"), cm("5")], [st("2", "closed"), st("6", "reopened")])
    @test [(e.kind, e.at) for e in evs] ==
          [(:state, "2"), (:push, "3"), (:comment, "3"), (:push, "5"), (:comment, "6"), (:state, "6")]
    @test isempty(W.activity_list([], [], []))
    # A review sorts as a comment does, and one from before the first comment
    # is in the list, where a push that old is not: julia#63333, whose changes
    # requested came two days before the only comment.
    rev(at) = Dict{String,Any}("kind" => "review", "at" => at, "by" => "r", "state" => "approved")
    evs = W.activity_list([Dict{String,Any}("created_at" => "3")], [cm("1"), cm("3")],
                          [rev("1"), rev("3"), st("3", "closed")])
    @test [(e.kind, e.at) for e in evs] ==
          [(:review, "1"), (:push, "3"), (:comment, "3"), (:review, "3"), (:state, "3")]
    # It is cut with the comments of its age, and only when some were cut; a
    # state change is kept either way.
    co(at) = Dict{String,Any}("created_at" => at)
    all3 = [co("2"), co("4"), co("6")]
    sts = [rev("1"), st("1", "closed"), rev("3"), rev("5")]
    @test W.Events.thread_window(all3, sts, 3) == (all3, sts)
    cs, kept = W.Events.thread_window(all3, sts, 2)
    @test cs == all3[2:3]
    @test [(e["kind"], e["at"]) for e in kept] == [("closed", "1"), ("review", "5")]
    @test W.Events.thread_window([], sts, 0) == ([], sts)
    # With no comments at all, every push is inside the window.
    @test [e.kind for e in W.activity_list([], [cm("1"), cm("2")], [])] == [:push]
end

@testset "a range-diff is one node per commit" begin
    txt = """
1:  8aee051 ! 1:  1565527 change two
    @@ f.txt
     @@
      one
     -two
    -+TWO
    ++TWOO
      three
      four
2:  7005033 < -:  ------- change four
-:  ------- > 2:  319d524 change four
-:  ------- > 3:  df0f13a change one
"""
    ns = W.rangediff_nodes(txt)
    @test length(ns) == 4
    @test [unstyled(n.header) for n in ns] ==
          ["changed   1565527  change two", "gone      7005033  change four",
           "new       319d524  change four", "new       df0f13a  change one"]
    # A commit the rebase dropped keeps the sha it had, since the other column
    # is `-------`; a pair that differs opens, and a commit with no pair -
    # new or gone, all of it, and only ever its own diff under it - folds.
    @test [n.open for n in ns] == [true, false, false, false]
    @test occursin("TWOO", ns[1].raw) && isempty(ns[2].raw)

    # The colour says which range a line is in, which is the whole question
    # here - the inner diff is a change both versions make.
    @test faces(W.rangeline("    ++TWOO")) == ["    ++TWOO" => W.THEME.diff_add]
    @test faces(W.rangeline("    -+TWO")) == ["    -+TWO" => W.THEME.diff_del]
    # And it is drawn so, on the node's rows, where the raw text is plain.
    @test faces(first(W.nodelines(ns[1], 80))) == faces(W.rangeline(split(ns[1].raw, "\n")[1]))
    @test W.rangeline("     -two") == "     -two"
    @test W.rangeline("   ") == "   "          # too short to have a marker
    @test unstyled(W.rangeline("     @@")) == "     @@"

    # Past nine commits git right-aligns the numbers and every row gains a
    # leading space. Anchoring on the digit matched none of them.
    wide = W.rangediff_nodes(join([" -:  ------- >  $i:  abcdef$i commit $i" for i in 1:10],
                                  "\n") * "\n")
    @test length(wide) == 10
    @test unstyled(wide[10].header) == "new       abcdef10  commit 10"

    # A diff whose own content looks like a range-diff header. Not a contrived
    # case: this file is full of such lines, so reviewing a change to it was
    # exactly what would break. git reported one pair; the parser read three,
    # and the real diff went under the second invented heading.
    trap = """
1:  bc0f10e ! 1:  b54f028 tweak
    @@ doc.md
      1:  8aee051 ! 1:  1565527 change two
      2:  7005033 < -:  ------- change four
     -VALUE
    -+OLDVALUE
    ++NEWVALUE
      more
"""
    tn = W.rangediff_nodes(trap)
    @test length(tn) == 1
    @test unstyled(tn[1].header) == "changed   b54f028  tweak"
    # And the body it kept is all of it, the header-shaped rows included.
    @test occursin("1565527", unstyled(tn[1].raw))
    @test occursin("NEWVALUE", unstyled(tn[1].raw))
    # Four spaces is what says "body", so a header is never indented that far
    # and an inner diff line never is not.
    @test W.RANGE_PAIR !== nothing
    @test match(W.RANGE_PAIR, "      1:  aaaaaaa ! 1:  bbbbbbb x") === nothing
    @test match(W.RANGE_PAIR, " 1:  aaaaaaa ! 1:  bbbbbbb x") !== nothing

    # A run of `=` commits keeps its header and folds.
    eq = W.rangediff_nodes("1:  aaaaaaa = 1:  bbbbbbb same commit\n")
    @test length(eq) == 1 && !eq[1].open
    @test occursin("unchanged", unstyled(eq[1].header))
    # Text that is not a range-diff at all yields nothing rather than one node
    # of noise.
    @test isempty(W.rangediff_nodes("fatal: not a git repository\n"))
end

@testset "p says what it cannot show, and then shows it" begin
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    root = mktempdir()
    try
        # An issue has no branch, and says that rather than failing a git call.
        issue = W.Item(url = "https://github.com/o/r/issues/3", ref = "r#3",
                       repo = "o/r", number = 3, title = "t", is_pr = false)
        @test occursin("not a pull request", W.pushed_nodes(issue)[1].header)

        u = "https://github.com/o/r/pull/4"
        it = W.Item(url = u, ref = "r#4", repo = "o/r", number = 4, title = "t")
        # Never marked done, so there is no old head and the pane says which
        # key makes one.
        ns = W.pushed_nodes(it)
        @test occursin("nothing to compare", ns[1].header) && occursin("`e`", ns[1].raw)

        # A real branch, rebased onto a base that moved ten commits under it,
        # with the old head recorded. The file is long enough for
        # `git range-diff` to pair the two versions of the commit rather than
        # reporting one dropped and one added - which is its own answer to a
        # rewrite that kept nothing, and not the one being tested here.
        main = joinpath(root, "main"); mkpath(main)
        W.git(main, "init", "--quiet", "--initial-branch=master", ".")
        W.git(main, "config", "user.email", "t@e.com")
        W.git(main, "config", "user.name", "t")
        lines(x) = join(vcat(["line $i" for i in 1:20], [x], ["line $i" for i in 21:40]), "\n")
        write(joinpath(main, "f.txt"), lines("middle"))
        W.git(main, "add", "f.txt"); W.git(main, "commit", "--quiet", "-m", "base")
        base = strip(W.git(main, "rev-parse", "HEAD"))
        write(joinpath(main, "f.txt"), lines("TWO"))
        W.git(main, "commit", "--quiet", "-am", "change the middle")
        old = strip(W.git(main, "rev-parse", "HEAD"))
        # Ten commits of somebody else's work land on the base.
        W.git(main, "checkout", "--quiet", "master")
        W.git(main, "reset", "--quiet", "--hard", base)
        for i in 1:10
            write(joinpath(main, "m.txt"), string("master ", i))
            W.git(main, "add", "m.txt")
            W.git(main, "commit", "--quiet", "-m", "master work $i")
        end
        moved = strip(W.git(main, "rev-parse", "HEAD"))
        # And the branch is rebased onto it, with one line changed again.
        write(joinpath(main, "f.txt"), lines("TWOO"))
        W.git(main, "add", "f.txt")
        W.git(main, "commit", "--quiet", "-m", "change the middle")
        newh = strip(W.git(main, "rev-parse", "HEAD"))
        W.git(main, "reset", "--quiet", "--hard", moved)
        # The head it stands at now comes off the item, so nothing shells out.
        # `base` names the branch it is to be merged into, which is what keeps
        # the ten out of the answer.
        rebased = W.Item(url = u, ref = "r#4", repo = "o/r", number = 4, title = "t",
                         head = newh, base = "master")

        W.set_done_mark(u, "2026-09-01T00:00:00Z", old)
        # A base that has only ever gone forwards, in the cache so as not to ask.
        W.cache_put(W.Events.bases_key(u, "master"), String[])
        # No checkout pinned yet: the pane names both commits and says how to
        # pin one, because nothing else in the program can answer this.
        ns = W.pushed_nodes(rebased)
        @test occursin("no checkout pinned", ns[1].header)
        @test occursin(first(old, 8), ns[1].raw) && occursin("wl repo add", ns[1].raw)

        W.save_repo!("o/r", ["worktree" => main])
        @test W.repo_path("o/r") == main

        # **The whole point of carrying the base.** Measured from it, the answer
        # is the one commit that changed; measured from where the two heads meet
        # - which is what `old...new` does and what an item with no base falls
        # back to - it is that commit plus all ten of somebody else's.
        ns = W.pushed_nodes(rebased)
        @test occursin("rebased", unstyled(ns[1].header))
        @test occursin("onto 10 newer commits", unstyled(ns[1].header))
        @test occursin(string(first(old, 8), " \u2192 ", first(newh, 8)),
                       unstyled(ns[1].header))
        @test count(n -> n.kind === :plain && !isempty(n.raw), ns) == 2
        @test length(ns) == 3              # the lead, the whole branch, one commit
        @test any(n -> occursin("TWOO", n.raw), ns)
        # The whole branch, folded because the one pair explains it, is the
        # branch's diff against the base then against now - and the base's ten
        # are in neither side of that.
        whole = ns[2]
        @test startswith(unstyled(whole.header), "whole") && !whole.open
        @test occursin("TWOO", whole.raw) && !occursin("master", whole.raw)
        @test !any(n -> occursin("master work", unstyled(n.header)), ns)

        # Without it, the ten come back - as the rows this change exists to
        # remove, and as a pane that says so rather than pretending otherwise.
        nobase = W.Item(url = u, ref = "r#4", repo = "o/r", number = 4, title = "t",
                        head = newh)
        ns = W.pushed_nodes(nobase)
        @test occursin("rewritten", unstyled(ns[1].header))   # no base, so no "onto"
        @test occursin("no base branch to measure from", ns[1].raw)
        @test count(n -> occursin("master work", unstyled(n.header)), ns) == 10
        # git prints a new commit as its header alone; each is its own diff
        # here, folded, and drawn as the new side.
        mw = ns[findfirst(n -> occursin("master work 3", unstyled(n.header)), ns)]
        @test !mw.open && occursin("\n    +master 3", mw.raw)
        @test occursin("diff --git a/m.txt b/m.txt", mw.raw)
        @test faces(W.rangeline("    +master 3")) == ["    +master 3" => W.THEME.diff_add]
        # And a commit that is gone the same way, from the other side: the
        # branch remade as one commit to another file, which pairs with
        # nothing, so the old one is gone and its diff is what it did.
        W.git(main, "checkout", "--quiet", "--detach", base)
        write(joinpath(main, "g.txt"), "other\n")
        W.git(main, "add", "g.txt"); W.git(main, "commit", "--quiet", "-m", "another way")
        other = strip(W.git(main, "rev-parse", "HEAD"))
        remade = W.pushed_nodes(W.Item(url = u, ref = "r#4", repo = "o/r", number = 4,
                                       title = "t", head = other, base = "master"))
        @test [first(unstyled(n.header), 4) for n in remade[2:end]] ==
              ["whol", "gone", "new "]
        # Paired with nothing, the commits cannot say what changed; the whole
        # branch can, and is open. Both heads stand on the same commit of the
        # base, so it is the plain diff between them.
        @test remade[2].open && occursin("\n    +other", remade[2].raw)
        @test occursin("\n    -TWO", remade[2].raw) && occursin("\n    +middle", remade[2].raw)
        gone = remade[3]
        @test occursin(first(old, 7), unstyled(gone.header)) && !gone.open
        @test occursin("diff --git a/f.txt b/f.txt", gone.raw)
        @test occursin("\n    -middle", gone.raw) && occursin("\n    +TWO", gone.raw)
        @test occursin("\n    +other", remade[4].raw)

        # A push that only added to the branch is a plain diff instead, and
        # counts what arrived.
        W.git(main, "checkout", "--quiet", "--detach", newh)
        write(joinpath(main, "f.txt"), string(lines("TWOO"), "\nTHREE"))
        W.git(main, "commit", "--quiet", "-am", "add a line")
        ahead = strip(W.git(main, "rev-parse", "HEAD"))
        W.set_done_mark(u, "2026-09-01T00:00:00Z", newh)
        ns = W.pushed_nodes(W.Item(url = u, ref = "r#4", repo = "o/r", number = 4,
                                   title = "t", head = ahead, base = "master"))
        @test occursin("1 commit added", unstyled(ns[1].header))
        @test any(n -> n.kind === :diff && occursin("THREE", n.raw), ns)

        # Standing where you left it is a sentence too, and points at `h` for
        # the half of "what changed" that is not the branch.
        W.set_done_mark(u, "2026-09-01T00:00:00Z", ahead)
        ns = W.pushed_nodes(W.Item(url = u, ref = "r#4", repo = "o/r", number = 4,
                                   title = "t", head = ahead, base = "master"))
        @test occursin("nothing pushed", ns[1].header) && occursin("`h`", ns[1].raw)

        # With no `done_head` - a row read by the floor, or by `s` or `x` -
        # the refresh's copy on the row is what it measures from, and the
        # one `e` wrote beats it wherever there is one.
        W.set_done_mark(u, nothing)
        ns = W.pushed_nodes(W.Item(url = u, ref = "r#4", repo = "o/r", number = 4,
                                   title = "t", head = ahead, base = "master",
                                   read_head = newh))
        @test occursin("1 commit added", unstyled(ns[1].header))
        W.set_done_mark(u, "2026-09-01T00:00:00Z", ahead)
        ns = W.pushed_nodes(W.Item(url = u, ref = "r#4", repo = "o/r", number = 4,
                                   title = "t", head = ahead, base = "master",
                                   read_head = newh))
        @test occursin("nothing pushed", ns[1].header)
    finally
        W.LOCAL[] = keep
    end
end

@testset "p measures a stacked pull request whose base went with the stack" begin
    # julia#63576 (2026-11-09): based on another pull request's branch, which
    # the stack's merge deleted. The tracking ref still held that branch as a
    # fetch a month before saw it, ahead of a rebase over master, and every
    # commit master gained in between came out as pushed.
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    root = mktempdir()
    try
        main = joinpath(root, "main"); mkpath(main)
        g(a...) = W.git(main, a...)
        g("init", "--quiet", "--initial-branch=master", ".")
        g("config", "user.email", "t@e.com"); g("config", "user.name", "t")
        lines(x, y) = join(vcat(["line $i" for i in 1:20], [x], ["line $i" for i in 21:40],
                                [y], ["line $i" for i in 41:60]), "\n")
        write(joinpath(main, "f.txt"), lines("a", "b"))
        g("add", "f.txt"); g("commit", "--quiet", "-m", "base")
        m0 = strip(g("rev-parse", "HEAD"))
        bare = joinpath(root, "o.git"); g("init", "--quiet", "--bare", bare)
        g("remote", "add", "origin", bare)
        # The stack: its base pull request's commit, then this one's.
        g("checkout", "--quiet", "-b", "stackbase")
        write(joinpath(main, "f.txt"), lines("A", "b")); g("commit", "--quiet", "-am", "the base pr")
        g("push", "--quiet", "origin", "master", "stackbase")
        write(joinpath(main, "f.txt"), lines("A", "B")); g("commit", "--quiet", "-am", "this pr")
        old = strip(g("rev-parse", "HEAD"))
        # Master moves ten commits, and the stack is rebased onto it.
        g("checkout", "--quiet", "master")
        for i in 1:10
            write(joinpath(main, "m.txt"), string("master ", i))
            g("add", "m.txt"); g("commit", "--quiet", "-m", "master work $i")
        end
        g("checkout", "--quiet", "--detach")
        write(joinpath(main, "f.txt"), lines("A", "b")); g("commit", "--quiet", "-am", "the base pr")
        b1 = strip(g("rev-parse", "HEAD"))
        write(joinpath(main, "f.txt"), lines("A", "BB")); g("commit", "--quiet", "-am", "this pr")
        newh = strip(g("rev-parse", "HEAD"))
        g("checkout", "--quiet", "master")
        g("push", "--quiet", "origin", "master")
        # The stack merged, and its base branch with it is gone from the
        # remote; the tracking ref here is the copy from before the rebase.
        g("push", "--quiet", "origin", "--delete", "stackbase")
        g("update-ref", "refs/remotes/origin/stackbase", strip(g("rev-parse", "stackbase")))
        @test W.fetch_base!(main, "o/r", "stackbase") === :missing
        W.save_repo!("o/r", ["worktree" => main])

        u = "https://github.com/o/r/pull/5"
        W.set_done_mark(u, "2026-10-05T00:00:00Z", old)
        it = W.Item(url = u, ref = "r#5", repo = "o/r", number = 5, title = "t",
                    head = newh, base = "stackbase", base_sha = b1)
        # What GitHub says the base has been, in the cache so as not to ask:
        # the stack's commit as it was is the base's, and no row.
        W.cache_put(W.Events.bases_key(u, "stackbase"), [strip(g("rev-parse", "stackbase~1"))])
        # Measured from where GitHub last saw the base: the ten are a number
        # in the header, not rows.
        ns = W.pushed_nodes(it)
        @test occursin("onto 11 newer commits", unstyled(ns[1].header))
        @test !occursin("was 2", unstyled(ns[1].header))
        @test !any(n -> occursin("master work", unstyled(n.header)), ns)
        @test !any(n -> occursin("the base pr", unstyled(n.header)), ns)
        @test any(n -> occursin("this pr", unstyled(n.header)), ns)
        @test occursin(string("measured from `", first(strip(g("rev-parse", "stackbase~1")), 8), "`"), ns[1].raw)
        # With nothing said of it the row is there, by what became of it.
        W.cache_put(W.Events.bases_key(u, "stackbase"), String[])
        ns = W.pushed_nodes(it)
        @test occursin("1 commit, was 2", unstyled(ns[1].header))
        @test any(n -> startswith(unstyled(n.header), "landed") && occursin("the base pr", unstyled(n.header)), ns)
        @test occursin("has landed is in the base", ns[1].raw)
        @test occursin(string("`stackbase` at `", first(b1, 8), "`"), ns[1].raw)
        @test W.ensure_base!(main, "o/r", "stackbase"; sha = b1) == b1
        # Without a sha the stale copy is still not the answer; the heads'
        # merge base is the guess, and says so.
        @test W.ensure_base!(main, "o/r", "stackbase") == ""
        ns = W.pushed_nodes(W.Item(url = u, ref = "r#5", repo = "o/r", number = 5,
                                   title = "t", head = newh, base = "stackbase"))
        @test occursin("no base branch to measure from", ns[1].raw)
        # The sha beats the ref even for a branch the remote still has: it
        # came with the head, and the ref is only as good as its last fetch.
        # Without one, the fresh copy.
        @test W.ensure_base!(main, "o/r", "master"; sha = b1) == b1
        @test W.ensure_base!(main, "o/r", "master") == "refs/remotes/origin/master"
        # A sha the checkout has not got is fetched by itself when the branch
        # that held it is gone.
        clone = joinpath(root, "clone")
        W.git(root, "clone", "--quiet", bare, clone)
        @test !W.have_commit(clone, b1)
        g("push", "--quiet", "origin", string(b1, ":refs/keep/b1"))
        @test W.ensure_base!(clone, "o/r", "stackbase"; sha = b1) == b1
    finally
        W.LOCAL[] = keep
    end
end

@testset "a second p or d picks what to compare" begin
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    root = mktempdir()
    try
        main = joinpath(root, "main"); mkpath(main)
        W.git(main, "init", "--quiet", "--initial-branch=master", ".")
        W.git(main, "config", "user.email", "t@e.com")
        W.git(main, "config", "user.name", "t")
        write(joinpath(main, "f.txt"), "base\n")
        W.git(main, "add", "f.txt"); W.git(main, "commit", "--quiet", "-m", "base")
        W.git(main, "checkout", "--quiet", "-b", "topic")
        shas = String[]
        for (i, x) in enumerate(("ONE", "TWO", "THREE"))
            write(joinpath(main, string(lowercase(x), ".txt")), x)
            W.git(main, "add", "."); W.git(main, "commit", "--quiet", "-m", string("add ", x))
            push!(shas, strip(W.git(main, "rev-parse", "HEAD")))
        end
        W.save_repo!("o/r", ["worktree" => main])
        u = "https://github.com/o/r/pull/5"
        it = W.Item(url = u, ref = "r#5", repo = "o/r", number = 5, title = "t",
                    head = shas[3], base = "master", state = "OPEN")
        # The pull request's own commits, oldest first, off the checkout alone.
        @test [c[1] for c in W.item_commits(it)] == shas
        @test last(W.item_commits(it)[2]) == "add TWO"

        st = W.BState([it], "t")
        st.filters = W.everything(); W.refilter!(st)
        st.sel = 1; st.focus = :detail; st.mode = :diff
        ctrl = W.Controller()
        st.loaded = W.mode_key(st, it, :diff)

        # `d` on the diff is the picker: the whole of it first, then each
        # commit; shift lights a run, and `↵` takes the run.
        W.handle!(st, Int('d'), ctrl)
        v = last(ctrl.stack)
        @test v isa W.ChooseView && v.ranged
        @test [o[2] for o in v.options][1] === :whole && length(v.options) == 4
        W.handle!(v, W.K_DOWN, ctrl); W.handle!(v, W.K_DOWN, ctrl)
        W.handle!(v, (W.K_SHIFT | W.K_DOWN), ctrl)
        @test W.handle!(v, 13, ctrl) === :pop
        @test st.drange == (u, shas[2], shas[3], string("2 commits, ", first(shas[2], 8),
                                                       "..", first(shas[3], 8)))
        @test W.mode_key(st, it, :diff) == string(u, ":diff@", shas[2], "..", shas[3])
        ns = W.mode_nodes(:diff, it, W.utcnow(); range = last(W.picked_of(st, it)))
        @test occursin("2 commits", unstyled(ns[1].header))
        files = [get(n.meta, "file", "") for n in ns]
        @test "two.txt" in files && "three.txt" in files && !("one.txt" in files)
        @test all(n -> get(n.meta, "head", shas[3]) == shas[3], ns)
        # Opened again, the picker is on what the pane shows - the run lit -
        # so `↵` alone keeps it.
        W.handle!(st, Int('d'), ctrl)
        v = pop!(ctrl.stack)
        @test TermInput.chosen(getfield(v, :c)) == [3, 4]
        @test W.handle!(v, 13, ctrl) === :pop && st.drange[2:3] == (shas[2], shas[3])
        # One commit is that commit's diff; the whole pull request clears it.
        # A ranged pick is whatever is lit, so the cursor is moved there first.
        W.handle!(st, Int('d'), ctrl)
        v = pop!(ctrl.stack)
        W.select!(v, 2); W.pick!(v, 2)
        @test st.drange[2] == st.drange[3] == shas[1]
        W.handle!(st, Int('d'), ctrl)
        v = pop!(ctrl.stack)
        @test TermInput.chosen(getfield(v, :c)) == [2]
        W.select!(v, 1); W.pick!(v, 1)
        @test st.drange == ("", "", "", "") && W.mode_key(st, it, :diff) == string(u, ":diff")
        W.handle!(st, Int('d'), ctrl)
        @test TermInput.chosen(getfield(pop!(ctrl.stack), :c)) == [1]

        # `p` on what was pushed: where you last looked, then the snooze's
        # head, then each commit but the head, newest first.
        W.set_done_mark(u, "2026-09-01T00:00:00Z", shas[1])
        W.set_blocks!([u => W.snooze_stamps(nothing, "2026-09-02T00:00:00Z"; head = shas[2])])
        st.mode = :pushed
        st.loaded = W.mode_key(st, it, :pushed)
        W.handle!(st, Int('p'), ctrl)
        v = pop!(ctrl.stack)
        @test v isa W.ChooseView && !v.ranged
        vals = [o[2] for o in v.options]
        @test vals[1] === :look && vals[2] == (shas[2], "the snooze")
        @test [x[1] for x in vals[3:end-1]] == [shas[2], shas[1]]
        @test vals[end] === :other
        W.pick!(v, 2)
        @test st.pfrom == (u, shas[2], "the snooze")
        # And `p` again opens on it.
        W.handle!(st, Int('p'), ctrl)
        @test TermInput.selected(getfield(pop!(ctrl.stack), :c)) == 2
        ns = W.mode_nodes(:pushed, it, W.utcnow(); from = first(W.picked_of(st, it)))
        @test occursin("1 commit added", unstyled(ns[1].header))
        @test occursin("since the snooze", unstyled(ns[1].header))
        # And the default, from the last look, is two commits.
        W.pick!(v, 1)
        @test st.pfrom == ("", "", "")
        @test occursin("2 commits added", unstyled(W.mode_nodes(:pushed, it, W.utcnow())[1].header))
        # A name typed in is resolved once, to the commit it names now.
        W.pick!(v, length(v.options))
        pv = pop!(ctrl.stack)
        @test pv isa W.PromptView
        W.onpaste!(pv, "master", ctrl)
        @test W.handle!(pv, 13, ctrl) === :pop
        base = strip(W.git(main, "rev-parse", "master"))
        @test st.pfrom == (u, base, "master") && st.status == "since master"
        @test occursin("3 commits added", unstyled(W.mode_nodes(:pushed, it, W.utcnow();
                                                   from = first(W.picked_of(st, it)))[1].header))
        W.pick_pfrom!(st, it, main, "no-such-branch")
        @test st.pfrom == (u, base, "master") && occursin("no commit or branch", st.status)
        W.pick_pfrom!(st, it, main, "--all")
        @test st.pfrom == (u, base, "master") && occursin("not a commit", st.status)
    finally
        W.LOCAL[] = keep
    end
end

@testset "a diff that is one commit has its message on top" begin
    # What its author said it was for, read with the change: `d` on a pull
    # request of one commit, `d d` picking one, and `p` after one was pushed.
    # A node like the others - the subject on the header, the rest under it,
    # `o` opening the commit - and absent as soon as the diff is two commits,
    # which have a list of their own.
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    root = mktempdir()
    try
        main = joinpath(root, "main"); mkpath(main)
        W.git(main, "init", "--quiet", "--initial-branch=master", ".")
        W.git(main, "config", "user.email", "t@e.com")
        W.git(main, "config", "user.name", "Tess T")
        write(joinpath(main, "f.txt"), "base\n")
        W.git(main, "add", "f.txt"); W.git(main, "commit", "--quiet", "-m", "base")
        base = strip(W.git(main, "rev-parse", "HEAD"))
        W.git(main, "checkout", "--quiet", "-b", "topic")
        write(joinpath(main, "one.txt"), "ONE")
        W.git(main, "add", ".")
        W.git(main, "commit", "--quiet", "-m", "add ONE\n\nBecause #12 asked for it.\n\nAnd a second paragraph.\n")
        one = strip(W.git(main, "rev-parse", "HEAD"))
        W.save_repo!("o/r", ["worktree" => main])
        u = "https://github.com/o/r/pull/7"
        # With the base's sha, as the lanes carry it: without one and with no
        # remote to bring `master` up to date from, the checkout would not
        # answer for the diff and gh would be asked.
        it = W.Item(url = u, ref = "r#7", repo = "o/r", number = 7, title = "t",
                    head = one, base = "master", base_sha = base, state = "OPEN")

        # The message as git has it: the subject, the body, who and when.
        m = W.commit_message(main, one)
        @test m[1] == "add ONE" && m[2] == "Because #12 asked for it.\n\nAnd a second paragraph."
        @test m[3] == "Tess T" && W.ts(m[4]) !== nothing
        @test W.commit_message(main, "0" ^ 40) === nothing

        # `d`: the message first, open, then the one hunk.
        ns = W.diff_nodes(it)
        @test length(ns) == 2 && ns[2].meta["file"] == "one.txt"
        cn = ns[1]
        @test cn.open && cn.kind === :plain
        @test occursin(first(one, 8), unstyled(cn.header)) && occursin("add ONE", unstyled(cn.header))
        @test occursin("Tess T", unstyled(cn.header))
        @test cn.raw == "Because #12 asked for it.\n\nAnd a second paragraph."
        @test cn.meta["sha"] == one && cn.meta["repo"] == "o/r"    # `o` and `#12`
        @test cn.meta["url"] == string("https://github.com/o/r/commit/", one)
        @test !haskey(cn.meta, "file")                            # `[`/`]` step over it
        @test W.diff_size(ns) == (1, 0)
        # Its subject is what `y` copies of the header.
        @test cn.meta["src"] == string(first(one, 8), "  add ONE")

        # `o` on it is that commit, in the diff pane as in the thread.
        st = W.BState([it], "t")
        st.filters = W.everything(); W.refilter!(st)
        st.sel = 1; st.focus = :detail; st.mode = :diff
        st.nodes = ns; st.nrow = 1
        @test W.commit_target(st, 80) == one
        st.nrow = length(W.rows(ns, 80))
        @test W.commit_target(st, 80) === nothing

        # `d d` on the one commit says it too, under the pick's own lead.
        ns = W.commits_nodes(it, one, one, "picked")
        @test occursin("picked", unstyled(ns[1].header)) && ns[2].meta["sha"] == one
        @test ns[3].meta["file"] == "one.txt"

        # A second commit, and the whole is no longer one: no message, and
        # `p` from the first - one commit added - has the new one's.
        write(joinpath(main, "two.txt"), "TWO")
        W.git(main, "add", "."); W.git(main, "commit", "--quiet", "-m", "add TWO")
        two = strip(W.git(main, "rev-parse", "HEAD"))
        it = W.Item(url = u, ref = "r#7", repo = "o/r", number = 7, title = "t",
                    head = two, base = "master", base_sha = base, state = "OPEN")
        ns = W.diff_nodes(it)
        @test all(n -> !haskey(n.meta, "sha"), ns) && length(ns) == 2
        ns = W.commits_nodes(it, one, two, "both")
        @test all(n -> !haskey(n.meta, "sha"), ns)
        W.set_done_mark(u, "2026-09-01T00:00:00Z", one)
        ns = W.pushed_nodes(it)
        @test occursin("1 commit added", unstyled(ns[1].header))
        @test ns[2].meta["sha"] == two && occursin("add TWO", unstyled(ns[2].header))
        @test isempty(ns[2].raw)                                  # a subject alone
        @test ns[3].meta["file"] == "two.txt"
    finally
        W.LOCAL[] = keep
    end
end

@testset "an adopted branch has d and p, from its checkout" begin
    # No pull request to ask GitHub for a diff by, but the branch is here, and
    # a pull request opened from it would be measured from the default branch:
    # so `d` is that diff, from where the branch leaves it, and `p` is what has
    # moved since `e` recorded the tip - both from the checkout alone.
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    root = mktempdir()
    try
        main = joinpath(root, "main"); mkpath(main)
        W.git(main, "init", "--quiet", "--initial-branch=master", ".")
        W.git(main, "config", "user.email", "t@e.com")
        W.git(main, "config", "user.name", "t")
        write(joinpath(main, "f.txt"), "base\n")
        W.git(main, "add", "f.txt"); W.git(main, "commit", "--quiet", "-m", "base")
        W.git(main, "checkout", "--quiet", "-b", "wip")
        shas = String[]
        for x in ("ONE", "TWO")
            write(joinpath(main, string(lowercase(x), ".txt")), x)
            W.git(main, "add", "."); W.git(main, "commit", "--quiet", "-m", string("add ", x))
            push!(shas, strip(W.git(main, "rev-parse", "HEAD")))
        end
        # The default branch moves on after the branch left it; none of that
        # is the branch's.
        W.git(main, "checkout", "--quiet", "master")
        write(joinpath(main, "m.txt"), "master's\n")
        W.git(main, "add", "."); W.git(main, "commit", "--quiet", "-m", "on master")
        W.git(main, "checkout", "--quiet", "wip")
        W.save_repo!("o/r", ["worktree" => main])
        u = W.localurl("o/r", "wip")
        it = W.local_item(u, W.branchfor("o/r", "wip"))
        @test it.head == shas[2] && it.base == "master" && !it.is_pr
        @test W.head_sha(it) == shas[2]

        ns = W.diff_nodes(it)
        files = [get(n.meta, "file", "") for n in ns]
        @test sort(files) == ["one.txt", "two.txt"]
        @test all(n -> n.meta["head"] == shas[2], ns)
        @test all(n -> n.meta["url"] == it.web, ns)    # the compare page, not a `local:` key
        @test W.mode_cached(:diff, it)
        # Its commits are the picker's, as a pull request's are.
        @test [c[1] for c in W.item_commits(it)] == shas

        # `p`: nothing recorded yet, then the tip `e` recorded, then a commit
        # on top of it - which the item, from before the commit, does not
        # know about and the checkout does.
        @test occursin("nothing to compare", W.pushed_nodes(it)[1].header)
        W.set_done_mark(u, "2026-09-01T00:00:00Z", W.item_head(it))
        @test occursin("nothing pushed", W.pushed_nodes(it)[1].header)
        write(joinpath(main, "three.txt"), "THREE")
        W.git(main, "add", "."); W.git(main, "commit", "--quiet", "-m", "add THREE")
        ns = W.pushed_nodes(it)
        @test occursin("1 commit added", unstyled(ns[1].header))
        @test any(n -> get(n.meta, "file", "") == "three.txt", ns)
        @test occursin("three.txt", join([get(n.meta, "file", "") for n in W.diff_nodes(it)], " "))

        # And nothing to say on GitHub about any of it.
        st = W.BState([it], "t")
        st.filters = W.everything(); W.refilter!(st)
        st.sel = 1; st.focus = :detail; st.mode = :diff
        ctrl = W.Controller()
        st.loaded = W.mode_key(st, it, :diff)
        W.handle!(st, Int('C'), ctrl)
        @test occursin("local branch", st.status) && isempty(ctrl.stack)
        W.handle!(st, Int('d'), ctrl)
        v = pop!(ctrl.stack)
        @test v isa W.ChooseView && v.options[1][1] == "the whole branch"
    finally
        W.LOCAL[] = keep
    end
end

@testset "the refresh keeps the head as of the mark on the row" begin
    row(moved, head; kw...) = Dict{String,Any}("moved_at" => moved, "head_sha" => head,
                                               (String(k) => v for (k, v) in kw)...)
    floor = "2026-09-10T00:00:00Z"
    # First sight, under the floor: the head now is the head you are read at.
    @test W.read_head(row("2026-09-05T00:00:00Z", "aaa"), nothing, floor) == "aaa"
    # First sight, past it: nothing is known about the head at the floor.
    @test W.read_head(row("2026-09-12T00:00:00Z", "bbb"), nothing, floor) == ""
    # A push past the floor: the head before it, off the row it replaces.
    old = row("2026-09-05T00:00:00Z", "aaa"; read_head = "aaa")
    new = row("2026-09-12T00:00:00Z", "bbb")
    @test W.read_head(new, old, floor) == "aaa"
    # Another past it: carried, since the old row was not under it either.
    newer = row("2026-09-14T00:00:00Z", "ccc")
    @test W.read_head(newer, row("2026-09-12T00:00:00Z", "bbb"; read_head = "aaa"), floor) == "aaa"
    # Read again - a stamp past the push - and it is the head now.
    @test W.read_head(newer, new, "2026-09-15T00:00:00Z") == "ccc"
    # Said unread: no mark to be at, so what the row had stays.
    @test W.read_head(newer, row("2026-09-12T00:00:00Z", "bbb"; read_head = "aaa"), nothing) == "aaa"
    # An issue has no head, and records none.
    @test W.read_head(row("2026-09-05T00:00:00Z", ""), nothing, floor) == ""
end

@testset "a thread opens on the rule, not at the top" begin
    ENV["COLUMNS"], ENV["LINES"] = "150", "40"
    st = mkstate()
    st.diw = 80
    st.nodes = [W.Node("ann  2026-09-01   first", "a", :md, true),
                W.Node("bob  2026-09-02   second", "b", :md, true),
                W.Node("new since you last looked", "", :plain, true),
                W.Node("cat  2026-09-03   third", "c", :md, true)]
    st.nodes[3].meta["newmark"] = true
    r, top = W.openrow(st)
    @test st.nodes[W.rows(st.nodes, st.diw)[r].node] === st.nodes[3]
    @test top == max(1, r - 1)
    # No rule, and it opens where it always did.
    delete!(st.nodes[3].meta, "newmark")
    @test W.openrow(st) == (1, 1)
end
