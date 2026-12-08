# What the uppercase keys write, and which view each of them opens. None of
# it has ever been sent - see Infrastructure in TODO.md for the token.

"""The composer inside whatever was pushed.

A composer is drawn beside the thing it is about wherever the screen has room,
so what lands on the stack is the pair and not the box - and every assertion
below is about the box. `SPLIT_MIN` is 150 and these run at 160.
"""
composer(v) = v isa W.SideView ? v.inner : v

@testset "five remarks are one review" begin
    # GitHub's own answer to batching is a pending review: a draft that lives on
    # GitHub, is visible only to its author, and is submitted later as one
    # thing. Nothing here stores it, so quitting cannot lose it.
    ENV["COLUMNS"], ENV["LINES"] = "160", "50"
    st = mkstate()
    ctrl = W.Controller(); ctrl.running = true
    it = st.items[st.sel]
    st.batch = W.mkbatch(it.url, it.ref, "PRR_x", 3)
    # It is visible while it accumulates, in both places that say what is going
    # on: the footer count and the metadata pane.
    @test occursin("A review(3)", unstyled(frame(st, 160, 50)))
    @test any(l -> occursin("draft", l) && occursin("3 comments", l),
              unstyled.(W.meta_lines(st, it, 50)))
    # And it belongs to one item, not to the browser.
    @test W.batch_of(st, it) !== nothing
    other = first(x for x in st.items if x.url != it.url)
    @test W.batch_of(st, other) === nothing

    # Walking away from it asks once. Moving within the same item does not -
    # `tab` changes pane, and `j` in the detail moves a cursor through a body.
    W.handle!(st, Int('\t'), ctrl)
    @test st.focus === :detail && isempty(ctrl.stack)
    W.handle!(st, Int('j'), ctrl)
    @test isempty(ctrl.stack)
    W.handle!(st, Int('\t'), ctrl)
    @test st.focus === :list && isempty(ctrl.stack)
    W.handle!(st, Int('j'), ctrl)
    v = last(ctrl.stack)
    @test v isa W.ConfirmView && v.title == "Draft review"
    @test any(n -> occursin("3 comments are written and not sent", n), split(v.note, '\n'))
    # `A` is the answer, because `A` is what submits a review from the item
    # itself: a question about a draft should not need a key of its own.
    @test occursin("A submits it now", v.hint)
    # Every other key leaves it where it is - it is durable, and this is a
    # reminder rather than a deadline. The draft is *kept*, not forgotten: this
    # program is the only thing that mentions it anywhere but the pull request
    # itself, so dropping it here is how one ends up remembered by nobody.
    @test W.handle!(v, Int('j'), ctrl) === :pop
    pop!(ctrl.stack)
    @test st.batch !== nothing && st.batch.asked
    st.status = ""                       # the status row is the keys row's own
    @test occursin("A review(3)", unstyled(frame(st, 160, 50)))   # still shown

    # `Esc` takes the move back. The question exists because the cursor walked
    # off the item, so the key that means "no" has to be able to undo the thing
    # it is saying no to - otherwise staying put means dismissing the box and
    # walking back by hand, past the item you just left.
    st.sel = findfirst(x -> x.url == it.url, st.items)
    st.batch = W.mkbatch(it.url, it.ref, "PRR_x", 3)
    W.handle!(st, Int('j'), ctrl)
    esc = last(ctrl.stack)
    @test esc isa W.ConfirmView && occursin("esc goes back to it", esc.hint)
    @test W.curl(st) != it.url                     # the move has happened
    @test W.handle!(esc, 27, ctrl) === :pop
    pop!(ctrl.stack)
    @test W.curl(st) == it.url                     # ...and been taken back
    # And the question is armed again, so stepping off asks a second time
    # rather than letting the draft leave in silence.
    @test !st.batch.asked
    W.handle!(st, Int('j'), ctrl)
    @test last(ctrl.stack) isa W.ConfirmView
    @test W.handle!(last(ctrl.stack), Int('j'), ctrl) === :pop
    pop!(ctrl.stack)

    # Having asked once, moving between other items asks nothing.
    W.handle!(st, Int('j'), ctrl)
    @test isempty(ctrl.stack) && st.batch.asked
    # Walking off it again is what re-arms the question, which is to say: going
    # back to the item is what says you are still working on it.
    st.sel = findfirst(x -> x.url == it.url, st.items)
    W.handle!(st, Int('j'), ctrl)
    @test last(ctrl.stack) isa W.ConfirmView
    empty!(ctrl.stack)
    @test st.batch !== nothing && st.batch.asked

    # Quitting asks its own question and asks it every time - being dismissed
    # once on the way past the item is not an answer about leaving. The draft is
    # a row in that question rather than a dialog in front of it.
    st.batch = W.mkbatch(it.url, it.ref, "PRR_x", 1; asked = true)
    st.sel = findfirst(x -> x.url == it.url, st.items)
    @test W.handle!(st, Int('q'), ctrl) === :ok
    v2 = last(ctrl.stack)
    @test v2 isa W.ConfirmView && v2.title == "Quit"
    @test any(n -> occursin("1 comment is written and not sent", n), split(v2.note, '\n'))
    # And `y` gets out, however often the draft has been mentioned before. This
    # is the fix: the draft question used to be asked in front of this one and
    # re-armed itself, so a held draft made quitting unreachable.
    @test W.handle!(v2, Int('y'), ctrl) === :quit
    # `A` submits instead, and goes to the verdict, which is where a draft is
    # sent from. It answers the question, so the box that asked it comes off.
    # The count is GitHub's, asked as the question is put: the one in hand
    # was 1, and the draft has three.
    was_ask = W.REVIEW_ASK[]
    W.REVIEW_ASK[] = url -> (id = "PR_x", review = st.batch.review, n = 3, head = "")
    @test W.handle!(v2, Int('A'), ctrl) === :pop
    v3 = last(ctrl.stack)
    @test v3 isa W.ChooseView && occursin("a draft with 3 comments is waiting", v3.note)
    @test st.batch.n == 3
    # In words, each: the verdicts with a note, the two that go as they are,
    # and the way out of one that should never have been started.
    @test [o[2] for o in v3.options] ==
          ["APPROVE", "REQUEST_CHANGES", "COMMENT", "APPROVE_NOW", "SEND_NOW", "DISCARD"]
    @test v3.options[5][1] == "send the draft as it stands: 3 comments, no note"
    @test v3.options[6][1] == "throw the draft away, 3 comments with it"
    empty!(ctrl.stack)
    # No answer keeps the count last known; a draft GitHub no longer has is
    # let go of, and the question is the one for an item with none.
    W.REVIEW_ASK[] = url -> error("offline")
    W.review_action(st, ctrl, st.items[st.sel])
    @test occursin("3 comments", last(ctrl.stack).note)
    empty!(ctrl.stack)
    W.REVIEW_ASK[] = url -> (id = "PR_x", review = "", n = 0, head = "")
    W.review_action(st, ctrl, st.items[st.sel])
    @test st.batch === nothing && occursin("is gone", st.status)
    @test length(last(ctrl.stack).options) == 4 && !occursin("draft", last(ctrl.stack).note)
    W.REVIEW_ASK[] = was_ask
    empty!(ctrl.stack)
    st.batch = W.mkbatch(st.items[st.sel].url, st.items[st.sel].ref, "PRR_x", 1)

    # A draft on an item this dashboard no longer carries is left alone rather
    # than offered against whatever happens to be first: submitting a review to
    # the wrong pull request is not a recoverable mistake. Neither question
    # mentions it, and quitting still works.
    st.batch = W.mkbatch("https://github.com/o/r/pull/9", "r#9", "PRR_y", 2)
    @test W.draft_answer(st, ctrl) === nothing
    @test !W.batch_prompt!(st, ctrl, "")
    @test isempty(ctrl.stack)
    W.quit_prompt!(st, ctrl)
    v4 = last(ctrl.stack)
    @test !any(n -> occursin("written and not sent", n), split(v4.note, '\n'))
    @test W.handle!(v4, Int('y'), ctrl) === :quit
    empty!(ctrl.stack)
    st.batch = nothing
end

@testset "a draft is remembered where GitHub will not keep it" begin
    # The batch is this session's; the mark is the program's. What reconciles
    # them is the metadata of the item on screen, which is the only place a
    # pending review can be seen at all - so it is also the only thing that can
    # notice one submitted from github.com since the mark was written.
    st = mkstate()
    it = st.items[st.sel]
    @test isempty(W.load_drafts())
    st.metakey = it.url
    found() = (st.metapending = schedule(Task(() -> (meta = W.Events.item_meta(pending = "PRR_z"),
                                                     checks = nothing)));
               wait(st.metapending); W.collect_meta!(st))
    @test found()
    # Found, marked, and adopted as the batch in hand - a draft from an earlier
    # session is a draft. Its count is what GitHub last said of it, where
    # anything did (`known_review`); none where nothing ever asked.
    @test haskey(st.drafts, it.url)
    @test st.batch !== nothing && st.batch.url == it.url && st.batch.review == "PRR_z"
    @test st.batch.n == 0
    W.cache_put(string("review:", it.url), Dict("id" => "PR_x", "review" => "PRR_z", "n" => 4, "head" => ""))
    @test W.Events.known_review(it.url).n == 4
    @test found() && st.batch.n == 4
    # And not the count of some other draft that once was on it.
    W.cache_put(string("review:", it.url), Dict("id" => "PR_x", "review" => "PRR_old", "n" => 9, "head" => ""))
    @test found() && st.batch.n == 4         # this session's, which stands
    st.batch = nothing
    @test found() && st.batch.n == 0
    W.cache_drop(string("review:", it.url))
    @test W.Events.known_review(it.url) === nothing
    # And gone again, when the item says it is gone.
    st.metapending = schedule(Task(() -> (meta = W.Events.item_meta(), checks = nothing)))
    wait(st.metapending)
    @test W.collect_meta!(st)
    @test !haskey(st.drafts, it.url) && st.batch === nothing
    @test isempty(W.load_drafts())
end

@testset "the merge answer lands on its own, after the reviews" begin
    # `mergeable` is what GitHub computes lazily, and it comes back well after
    # the reviewers and the checks do - so it is a task beside the pane's
    # rather than inside it, and a frame that has the reviews does not wait.
    st = mkstate()
    it = st.items[st.sel]
    st.metakey = it.url
    ms = W.Events.merge_info(id = "x", oid = "o", state = "OPEN", mergeable = "MERGEABLE",
                             status = "BEHIND", base = "master", commits = 1)
    slow = Channel{Bool}(1)
    meta = W.Events.item_meta()
    st.metapending = schedule(Task(() -> (meta = meta, checks = nothing)))
    st.mergepending = schedule(Task(() -> (take!(slow); ms)))
    wait(st.metapending)
    # The reviews are in; the merge is still out, and says so.
    @test W.collect_meta!(st)
    @test st.meta !== nothing && st.merge === nothing && st.mergepending !== nothing
    says() = unstyled(join([l for l in W.meta_lines(st, W.Item(; url = it.url, ref = it.ref,
                                repo = it.repo, number = it.number, title = it.title,
                                is_pr = true, state = "OPEN"), 60)
                            if occursin("mergeable", l)], " "))
    @test occursin("loading", says())
    @test !W.collect_meta!(st)                  # nothing new yet
    put!(slow, true); wait(st.mergepending)
    @test W.collect_meta!(st)
    @test st.merge === ms && st.mergepending === nothing
    @test says() == "mergeable behind master"
    # With the CI beside it, the one thing the row repeats from the checks.
    ci = W.Item(; url = it.url, ref = it.ref, repo = it.repo, number = it.number,
                title = it.title, is_pr = true, state = "OPEN", ci = "FAILURE")
    @test unstyled(join([l for l in W.meta_lines(st, ci, 60) if occursin("mergeable", l)], " ")) ==
          "mergeable behind master  CI failed"
    @test W.ci_word("SUCCESS") == "CI passed" && W.ci_word("PENDING") == "CI pending" &&
          W.ci_word("ERROR") == "CI failed" && W.ci_word("") == ""
end

@testset "the one toolbar button worth having" begin
    # A suggestion is a review action - GitHub applies the block as a commit -
    # and it is unusable without the current text of the lines in front of you.
    # The rest of a markdown toolbar inserts characters anybody can type.
    ctrl = W.Controller()
    got = Ref("")
    v = W.EditorView("Comment on a.jl:10-12", "against abc1234", t -> got[] = t;
                     suggest = "```suggestion\nctx\nadded\n```")
    @test occursin("^r suggestion", unstyled(frame(v, 90, 16)))
    W.handle!(v, 18, ctrl)                                  # ^r
    # An empty composer takes the block whole, with a line under it to say why.
    @test W.text(v) == "```suggestion\nctx\nadded\n```\n"
    @test v.buf.row == length(v.buf.lines) && v.buf.col == 1
    @test occursin("suggestion inserted", v.status)
    # And it is ordinary text from there: the editor knows nothing about what
    # the block is, only where it went.
    for c in "why not"; W.handle!(v, W.keycode(c), ctrl); end
    @test endswith(W.text(v), "```\nwhy not")
    # A second one lands under the first rather than inside it.
    W.handle!(v, 18, ctrl)
    @test count("```suggestion", W.text(v)) == 2
    @test !occursin("suggestionwhy", W.text(v))

    # Nowhere to put one is said rather than silently doing nothing.
    v2 = W.EditorView("Comment on julia#1", "the item itself", identity)
    @test !occursin("^r", unstyled(frame(v2, 90, 16)))
    W.handle!(v2, 18, ctrl)
    @test occursin("nothing to suggest", v2.status) && isempty(W.text(v2))
end

@testset "what c writes to" begin
    ENV["COLUMNS"], ENV["LINES"] = "160", "50"
    st = mkstate()
    st.mode = :diff
    n = W.Node("a.jl  @@ 10,3 @@", " ctx\n-gone\n+added", :diff, true)
    merge!(n.meta, Dict{String,Any}("file" => "a.jl", "start" => 10, "count" => 3,
                                    "ostart" => 40, "ocount" => 2, "up" => 0, "down" => 0,
                                    "body" => " ctx\n-gone\n+added"))
    st.nodes = [n]
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    iw = W.layout(st, 160, 50).riw

    # Header row, then one row per diff line.
    st.nrow = 2; @test W.hunk_line_at(st, 1, iw) == (10, "RIGHT")   # context
    st.nrow = 3; @test W.hunk_line_at(st, 1, iw) == (41, "LEFT")    # deletion
    st.nrow = 4; @test W.hunk_line_at(st, 1, iw) == (11, "RIGHT")   # addition
    st.nrow = 1; @test W.hunk_line_at(st, 1, iw) === nothing        # the header

    # `o` lands on the new side whatever the row is: the checkout is the file
    # as it is now, and a deleted line opens at the line it sat before.
    st.nrow = 2; @test W.edit_target(st, iw) == ("a.jl", 10)
    st.nrow = 3; @test W.edit_target(st, iw) == ("a.jl", 11)
    st.nrow = 4; @test W.edit_target(st, iw) == ("a.jl", 11)
    st.nrow = 1; @test W.edit_target(st, iw) === nothing
    st.mode = :comments; st.nrow = 4
    @test W.edit_target(st, iw) === nothing
    st.mode = :diff

    st.nrow = 4
    t = W.compose_target(st, iw)
    @test t[1] === :line
    @test (t[2].file, t[2].line, t[2].side) == ("a.jl", 11, "RIGHT")
    # One line is no range - but it is still a line, and `^r` fills in what is
    # on it: a suggestion replacing one line is the commonest kind there is.
    @test t[2].start === nothing && t[2].text == ["added"]
    st.nrow = 2
    @test W.compose_target(st, iw)[2].text == ["ctx"]
    # A deleted line has nothing to replace, so there is nothing to suggest.
    st.nrow = 3
    @test isempty(W.suggestion(W.compose_target(st, iw)[2].text))
    st.nrow = 4

    # Dragging over the hunk is already a selection - it is how `y` copies
    # several rows - so a range comment needs no new gesture, only for `c` to
    # look at what is selected.
    st.sela, st.selb = 2, 4
    t2 = W.compose_target(st, iw)[2]
    @test (t2.start, t2.line, t2.side) == (10, 11, "RIGHT")
    # What it would replace: the new side of those lines, without the marker
    # column and without the line that is being deleted.
    @test t2.text == ["ctx", "added"]
    @test W.suggestion(t2.text) == "```suggestion\nctx\nadded\n```"
    @test isempty(W.suggestion(String[]))
    # A selection that runs off the end of the hunk still says which lines of
    # it were meant.
    st.sela, st.selb = 1, 99
    t3 = W.compose_target(st, iw)[2]
    @test (t3.start, t3.line) == (10, 11)
    st.sela = 0; st.selb = 0
    # Under `p`, when it is a plain diff from the head you last saw: a
    # right-side line is the head now, which is what GitHub anchors on, so it
    # is the same target as under `d`; the left side is the old head and not
    # the base, and `C` on it says so rather than commenting on the item.
    st.nodes = [n]; st.mode = :pushed
    st.nrow = 4
    tp = W.compose_target(st, iw)
    @test tp[1] === :line && (tp[2].line, tp[2].side) == (11, "RIGHT")
    st.nrow = 3
    @test W.compose_target(st, iw)[2].side == "LEFT"
    ctrl = W.Controller(); W.push_view!(ctrl, st)
    W.compose_action(st, ctrl, st.items[st.sel], iw)
    @test length(ctrl.stack) == 1 && occursin("head you last saw", st.status)
    st.mode = :diff
    # A review comment answers with its own thread instead.
    st.nodes = [W.Node("alice  2026-01-01", "a remark", :md, true)]
    st.nodes[1].meta["comment_id"] = 4242
    st.nrow = 1
    @test W.compose_target(st, iw) == (:reply, 4242)
    # Anything else is the item as a whole.
    st.nodes = [W.Node("prose", "text", :md, true)]
    @test W.compose_target(st, iw) == (:item, nothing)
end

@testset "a line comment is pinned to the commit its number came from" begin
    # `line: 11` means line 11 of *some* commit, and GitHub's default for
    # which is the head at the moment of posting - the head the diff was read
    # at only until somebody pushes. So the hunks carry the commit the checkout
    # diffed to, the target carries it off the hunk, and a new draft is pinned
    # to it outright.
    ENV["COLUMNS"], ENV["LINES"] = "160", "50"
    st = mkstate()
    u = st.items[st.sel].url
    ns = W.hunk_nodes("diff --git a/a.jl b/a.jl\n@@ -40,2 +10,2 @@\n ctx\n-gone\n+added",
                      string(u, "/files"); head = "a" ^ 40)
    @test ns[1].meta["head"] == "a" ^ 40
    # gh's copy names no commit, and neither does the target then.
    @test W.hunk_nodes("diff --git a/a.jl b/a.jl\n@@ -1 +1 @@\n-x\n+y", u)[1].meta["head"] == ""
    st.nodes = ns; st.mode = :diff
    st.loaded = string(u, ":", st.mode)
    iw = W.layout(st, 160, 50).riw
    st.nrow = 4
    t = W.compose_target(st, iw)
    @test t[1] === :line && t[2].head == "a" ^ 40

    sent = Any[]
    fake(q; vars) = (push!(sent, (q, vars));
                     (; addPullRequestReview = (; pullRequestReview = (; id = "PRR_new"))))
    none(url) = (id = "PR_x", review = "", n = 0, head = "")
    (stt, err) = W.Events.add_review_thread(u, "a.jl", 11, "RIGHT", "hm"; head = "a" ^ 40,
                                            state = none, graphql = fake)
    @test err == "" && stt.review == "PRR_new" && stt.head == "a" ^ 40
    @test occursin("commitOID: \$commit", sent[1][1]) && sent[1][2]["commit"] == "a" ^ 40
    # Without a commit, nothing is sent for it: GitHub's default, as before.
    empty!(sent)
    W.Events.add_review_thread(u, "a.jl", 11, "RIGHT", "hm"; state = none, graphql = fake)
    @test !haskey(sent[1][2], "commit")

    # A draft already open is pinned to whatever it started on, and the
    # mutation that appends to it cannot say otherwise - so a thread numbered
    # against another commit is refused, with the way out: send the draft,
    # then comment on the head now.
    held(url) = (id = "PR_x", review = "PRR_y", n = 2, head = "a" ^ 40)
    empty!(sent)
    (stt, err) = W.Events.add_review_thread(u, "a.jl", 11, "RIGHT", "hm"; head = "b" ^ 40,
                                            state = held, graphql = fake)
    @test stt === nothing && isempty(sent)
    @test occursin("draft review (2) is on aaaaaaaa", err) &&
          occursin("head is now bbbbbbbb", err) && occursin("A sends", err)
    # The same commit, or one side not knowing its commit, appends as before.
    fake2(q; vars) = (push!(sent, (q, vars)); (; addPullRequestReviewThread = (; thread = (; id = "T"))))
    (stt, err) = W.Events.add_review_thread(u, "a.jl", 11, "RIGHT", "hm"; head = "a" ^ 40,
                                            state = held, graphql = fake2)
    @test err == "" && stt.n == 3 && stt.head == "a" ^ 40
    unpinned(url) = (id = "PR_x", review = "PRR_y", n = 2, head = "")
    (stt, err) = W.Events.add_review_thread(u, "a.jl", 11, "RIGHT", "hm"; head = "b" ^ 40,
                                            state = unpinned, graphql = fake2)
    @test err == "" && stt.n == 3 && stt.head == ""
    W.cache_drop(string("review:", u))
end

@testset "[ and ] stop where the next hunk starts" begin
    keep = W.LOCAL[]
    W.LOCAL[] = fresh_local()
    root = mktempdir()
    try
        # Two changes in one file, far enough apart for git to make two hunks
        # of them, and one in another file whose numbering is nobody's fence.
        main = joinpath(root, "main"); mkpath(main)
        W.git(main, "init", "--quiet", "--initial-branch=master", ".")
        W.git(main, "config", "user.email", "t@e.com")
        W.git(main, "config", "user.name", "t")
        lines(a, b) = join([i == 5 ? a : i == 20 ? b : "line $i" for i in 1:40], "\n")
        write(joinpath(main, "f.txt"), lines("line 5", "line 20"))
        write(joinpath(main, "g.txt"), lines("line 5", "line 20"))
        W.git(main, "add", "."); W.git(main, "commit", "--quiet", "-m", "base")
        base = strip(W.git(main, "rev-parse", "HEAD"))
        write(joinpath(main, "f.txt"), lines("FIVE", "TWENTY"))
        write(joinpath(main, "g.txt"), lines("five", "line 20"))
        W.git(main, "commit", "--quiet", "-am", "change")
        head = strip(W.git(main, "rev-parse", "HEAD"))
        W.save_repo!("o/r", ["worktree" => main])

        u = "https://github.com/o/r/pull/4"
        it = W.Item(url = u, ref = "r#4", repo = "o/r", number = 4, title = "t",
                    head = head, base = "master")
        ns = W.hunk_nodes(W.git(main, "diff", base, head), u)
        @test [(n.meta["file"], n.meta["start"], n.meta["count"]) for n in ns] ==
              [("f.txt", 2, 7), ("f.txt", 17, 7), ("g.txt", 2, 7)]
        # A thread under the first hunk, which is what sits between two hunks
        # on screen and is not a hunk.
        insert!(ns, 2, W.Node("ann  2026-09-01   looks fine", "ok", :md, true))
        @test W.hunk_fence(ns, 1) == (0, 17)
        @test W.hunk_fence(ns, 3) == (8, typemax(Int))
        @test W.hunk_fence(ns, 4) == (0, typemax(Int))

        # Ten below the first hunk would be lines 9-18; the second hunk starts
        # at 17, so it stops at 16 and the mark says how far it got.
        @test W.expand_hunk!(ns, 1, it, 1) == ""
        @test ns[1].meta["down"] == 8
        @test occursin("↓8", ns[1].header)
        @test endswith(ns[1].raw, "line 15\n line 16")
        # And again does nothing more: the two show adjacent lines already.
        @test W.expand_hunk!(ns, 1, it, 1) == ""
        @test ns[1].meta["down"] == 8
        # Which the second hunk sees from its side.
        @test W.hunk_fence(ns, 3) == (16, typemax(Int))
        @test W.expand_hunk!(ns, 3, it, -1) == ""
        @test ns[3].meta["up"] == 0 && !occursin("↑", ns[3].header)
        # Still two nodes, each with its own header, rather than one merged.
        @test count(n -> n.kind === :diff, ns) == 3

        # The file's own ends are the other fence, as before.
        @test W.expand_hunk!(ns, 1, it, -1) == ""
        @test ns[1].meta["up"] == 1 && startswith(ns[1].raw, " line 1\n")
        @test W.expand_hunk!(ns, 3, it, 1) == ""
        @test W.expand_hunk!(ns, 3, it, 1) == ""
        @test ns[3].meta["down"] == 17 && endswith(ns[3].raw, " line 40")
        # The other file is fenced by nothing but its own length.
        @test W.expand_hunk!(ns, 4, it, 1) == ""
        @test ns[4].meta["down"] == 10
    finally
        W.LOCAL[] = keep
    end
end

@testset "the write keys open the right views" begin
    ENV["COLUMNS"], ENV["LINES"] = "160", "50"
    st = mkstate()
    ctrl = W.Controller()
    W.push_view!(ctrl, st)

    W.handle!(st, Int('C'), ctrl)          # capitals change things
    # 160 columns is room for both, so the composer arrives beside the diff it
    # is about rather than over it. `composer` is what reaches through the pair.
    @test last(ctrl.stack) isa W.SideView
    @test composer(last(ctrl.stack)) isa W.EditorView
    @test occursin(st.items[st.sel].ref, composer(last(ctrl.stack)).title)
    pop!(ctrl.stack)

    # A deleted line is a target on the old side: the left side of `d` is the
    # base, which is the diff GitHub numbers a `LEFT` comment against. The
    # composer says which side, since 41 on the new side is another line, and
    # offers no suggestion - there is nothing left to replace.
    st.mode = :diff
    n = W.Node("a.jl", " ctx\n-gone", :diff, true)
    merge!(n.meta, Dict{String,Any}("file" => "a.jl", "start" => 10, "count" => 2,
                                    "ostart" => 40, "ocount" => 2, "up" => 0, "down" => 0))
    st.nodes = [n]; st.nrow = 3
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    W.handle!(st, Int('C'), ctrl)
    cv = composer(last(ctrl.stack))
    @test cv isa W.EditorView && cv.title == "Comment on a.jl:41 (old side)"
    @test isempty(cv.suggest)
    pop!(ctrl.stack)

    # ...and lowercase still only looks: `c` is the checks pane now.
    W.handle!(st, Int('c'), ctrl)
    @test st.mode === :checks && length(ctrl.stack) == 1

    # Review: the picker opens, and picking pushes the composer *and keeps it* -
    # the picker pops itself, not whatever ended up on top.
    st.mode = :comments
    W.handle!(st, Int('A'), ctrl)
    ch = last(ctrl.stack)
    @test ch isa W.ChooseView
    @test [o[2] for o in W.shown(ch)] == ["APPROVE", "REQUEST_CHANGES", "COMMENT", "APPROVE_NOW"]
    # Numbered, and `5` is the draft sent: with no draft it picks nothing.
    @test W.handle!(ch, Int('5'), ctrl) === :ok && last(ctrl.stack) === ch
    @test W.handle!(ch, 13, ctrl) === :pop
    at = findlast(x -> x === ch, ctrl.stack); deleteat!(ctrl.stack, at)   # what run! does
    # The verdict is a question and stays a question; the body it opens is a
    # page to write on, and goes beside the diff with the other two.
    @test composer(last(ctrl.stack)) isa W.EditorView
    @test composer(last(ctrl.stack)).allow_empty                    # approve needs no words
    pop!(ctrl.stack)

    # A comment review with no draft under it is nothing without a body, and
    # the composer holds out for one. Over a draft, the line comments are the
    # review and the body is a covering note - optional, as on github.com.
    W.handle!(st, Int('A'), ctrl)
    ch = last(ctrl.stack)
    W.handle!(ch, W.K_DOWN, ctrl); W.handle!(ch, W.K_DOWN, ctrl)    # down to "comment"
    @test W.handle!(ch, 13, ctrl) === :pop
    at = findlast(x -> x === ch, ctrl.stack); deleteat!(ctrl.stack, at)
    @test !composer(last(ctrl.stack)).allow_empty
    @test occursin("wants a note", composer(last(ctrl.stack)).note)
    pop!(ctrl.stack)
    # Over a draft, `A` asks GitHub about it first; here GitHub is the suite.
    st.batch = W.mkbatch(st.items[st.sel].url, st.items[st.sel].ref, "PRR_1", 2)
    was_ask = W.REVIEW_ASK[]
    W.REVIEW_ASK[] = url -> (id = "PR_x", review = "PRR_1", n = 2, head = "")
    W.handle!(st, Int('A'), ctrl)
    W.REVIEW_ASK[] = was_ask
    ch = last(ctrl.stack)
    @test [o[2] for o in W.shown(ch)][5:end] == ["SEND_NOW", "DISCARD"]
    W.handle!(ch, W.K_DOWN, ctrl); W.handle!(ch, W.K_DOWN, ctrl)
    @test W.handle!(ch, 13, ctrl) === :pop
    at = findlast(x -> x === ch, ctrl.stack); deleteat!(ctrl.stack, at)
    @test composer(last(ctrl.stack)).allow_empty
    @test occursin("a note is optional; ^s sends the draft and its 2 comments",
                   composer(last(ctrl.stack)).note)
    pop!(ctrl.stack)
    # `6` asks once more before anything is deleted, and any key but `y`
    # keeps the draft, with nothing sent to GitHub.
    W.REVIEW_ASK[] = url -> (id = "PR_x", review = "PRR_1", n = 2, head = "")
    W.handle!(st, Int('A'), ctrl)
    W.REVIEW_ASK[] = was_ask
    ch = last(ctrl.stack)
    @test W.handle!(ch, Int('6'), ctrl) === :pop
    at = findlast(x -> x === ch, ctrl.stack); deleteat!(ctrl.stack, at)
    cv = last(ctrl.stack)
    @test cv isa W.ConfirmView && occursin("Throw away the draft", unstyled(cv.title))
    @test occursin("2 comments go with it", unstyled(cv.note))
    @test W.handle!(cv, Int('n'), ctrl) === :pop
    @test st.batch !== nothing && st.batch.review == "PRR_1"
    pop!(ctrl.stack)
    st.batch = nothing

    W.handle!(st, Int('L'), ctrl)
    lv = last(ctrl.stack)
    @test lv isa W.ChooseView && !isempty(W.shown(lv))
    @test all(startswith(o[1], "[x] ") || startswith(o[1], "[ ] ") for o in W.shown(lv))
end

@testset "a conflict is shown for as long as anything else" begin
    # `mergeable` is asked at its own window: a clean answer past it is not
    # shown at all, because the ways it goes wrong are silent - master moved, a
    # check finished. A conflict holds until somebody rebases, so an old one is
    # handed back like any other cached fact.
    hit(mergeable, age) = (Dict("mergeable" => mergeable), age)
    @test W.Events.merge_usable(hit("MERGEABLE", 5.0), 10.0)
    @test !W.Events.merge_usable(hit("MERGEABLE", 15.0), 10.0)
    @test W.Events.merge_usable(hit("CONFLICTING", 15.0), 10.0)
    @test !W.Events.merge_usable(nothing, 10.0)
    # And through `merge_state` itself, off an entry written a while ago.
    keepdir = W.CACHE_DIR[]
    W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    try
        u = "https://github.com/o/r/pull/3"
        v = Dict{String,Any}("id" => "PR_x", "oid" => "abc", "state" => "OPEN",
                             "draft" => false, "mergeable" => "CONFLICTING",
                             "status" => "DIRTY", "base" => "master", "commits" => 1,
                             "methods" => String[], "text" => Dict{String,Any}())
        W.write_atomic(W._slot(W.Events.merge_key(u)),
                       W.json_dumps((at = time() - 900, key = "k", value = v)))
        ms = W.Events.merge_state(u; ttl = 600.0, keep = 86_400.0)
        @test ms !== nothing && ms.mergeable == "CONFLICTING"
        # The same entry saying clean is past its window, and is not shown -
        # `merge_state` would go to the network for it, so the read it makes
        # is asked directly rather than the function.
        v["mergeable"] = "MERGEABLE"
        W.write_atomic(W._slot(W.Events.merge_key(u)),
                       W.json_dumps((at = time() - 900, key = "k", value = v)))
        h = W.cache_get(W.Events.merge_key(u), 600.0; keep_s = 86_400.0)
        @test h !== nothing && !W.Events.merge_usable(h, 600.0)
        # The windows the pane loads under, as `meta_cached` reads them.
        it = W.Item(url = u, ref = "r#3", repo = "o/r", number = 3, title = "t",
                    is_pr = true, state = "OPEN")
        @test !W.meta_cached(it)
        W.cache_put(W.Events.meta_key(u), Dict("x" => 1))
        W.cache_put(W.checks_key("o/r", 3), (state = "SUCCESS", contexts = []))
        @test !W.meta_cached(it)                    # the clean answer is too old
        W.cache_put(W.Events.merge_key(u), v)
        @test W.meta_cached(it)
    finally
        W.CACHE_DIR[] = keepdir
    end
end

@testset "merging, on the message GitHub would have written" begin
    # The state is put in the cache rather than fetched, which is the whole of
    # what makes this testable without a network: `merge_state` reads a hit back
    # through exactly the shape a fetch writes, so what the composer sees here
    # is what it would see off the wire. Nothing below sends anything - the last
    # question is answered with `esc` every time, and see Infrastructure.
    ENV["COLUMNS"], ENV["LINES"] = "160", "50"
    st = mkstate()
    ctrl = W.Controller(); W.push_view!(ctrl, st)
    it = st.items[st.sel]
    text2 = Dict{String,Any}(
        "SQUASH" => Dict{String,Any}("headline" => "a fix (#7)",
                                     "body" => "why it is a fix"),
        "MERGE" => Dict{String,Any}("headline" => "Merge pull request #7 from o/b",
                                    "body" => "a fix"),
        "REBASE" => Dict{String,Any}("headline" => "", "body" => ""))
    put(; methods = ["SQUASH", "MERGE"], status = "CLEAN", state = "OPEN", stack = false) =
        W.cache_put(string("merge:", it.url), Dict{String,Any}(
            "id" => "PR_x", "oid" => "abc1234def", "state" => state, "draft" => false,
            "mergeable" => "MERGEABLE", "status" => status, "base" => "master",
            "commits" => 3, "stack" => stack, "methods" => methods,
            "text" => Dict{String,Any}(m => text2[m] for m in methods)))

    # `M` opens the composer straight away. No picker in front of it: the
    # operation and the message it decides belong on one screen.
    put()
    W.handle!(st, Int('M'), ctrl)
    ev = composer(last(ctrl.stack))
    @test ev isa W.EditorView
    @test ev.title == string("Merge ", it.ref)
    # Squash, because this program prefers it where the repo allows it - not
    # because GitHub said so, which it cannot: `viewerDefaultMergeMethod` is
    # what *you* last merged with there. See TODO.md.
    @test W.text(ev) == "a fix (#7)\n\nwhy it is a fix"
    # The note is the whole of what is about to happen, so that finding out
    # never means reading a refusal.
    @test occursin("squash and merge", ev.note)
    @test occursin("3 commits into master", ev.note)
    # Whether GitHub will take it is a sentence, on a row of its own: "clean"
    # said nothing about what was clean.
    @test occursin("\nready to merge — no conflicts", ev.note)
    @test occursin("^x: create a merge commit", ev.note)
    @test occursin("^x cycles", unstyled(frame(ev, 90, 20)))
    @test occursin("⌥q rewraps", ev.hint)
    # The operation is the one bold word on the line, and the only one: `^x:`
    # names where the next press goes, not where this one is.
    @test faces(ev.note) == ["squash and merge" => W.THEME.bold]

    # `tab` is the choice. Silently, because the message in the buffer is still
    # the one this program put there a keystroke ago.
    @test W.handle!(ev, W.C_X, ctrl) === :ok
    @test W.text(ev) == "Merge pull request #7 from o/b\n\na fix"
    # The note goes with the buffer, because it is the only thing on this screen
    # that says which merge `^s` would send.
    @test occursin("create a merge commit · 3 commits into master", ev.note)
    @test occursin("^x: squash and merge", ev.note)
    @test faces(ev.note) == ["create a merge commit" => W.THEME.bold]
    @test occursin("now: create a merge commit", ev.status)
    @test length(ctrl.stack) == 2                       # no question asked
    # ...and round again, since one key can only say forwards. Two operations
    # here, so the second press is the way back.
    @test W.handle!(ev, W.C_X, ctrl) === :ok
    @test W.text(ev) == "a fix (#7)\n\nwhy it is a fix"
    @test occursin("squash and merge · 3 commits into master", ev.note)

    # Words that were typed exist in this buffer and in no other place, so the
    # key that would replace them asks first - the same rule `esc` follows.
    for c in " and why"; W.handle!(ev, W.keycode(c), ctrl); end
    @test endswith(W.text(ev), "and why")
    W.handle!(ev, W.C_X, ctrl)
    q = last(ctrl.stack)
    @test q isa W.ConfirmView && q.title == "Change the operation?"
    # Declining leaves the operation alone as well as the words: "no" to what
    # `tab` was going to do is no to the whole of it.
    @test W.handle!(q, Int('n'), ctrl) === :pop
    pop!(ctrl.stack)
    @test endswith(W.text(ev), "and why")
    W.handle!(ev, W.C_X, ctrl)
    q2 = last(ctrl.stack)
    @test W.handle!(q2, Int('y'), ctrl) === :pop
    pop!(ctrl.stack)
    @test W.text(ev) == "Merge pull request #7 from o/b\n\na fix"

    # `^s` does not merge. It asks, and the question can say what the composer
    # could not until the message was written.
    @test W.handle!(ev, W.C_S, ctrl) === :pop
    deleteat!(ctrl.stack, findlast(x -> composer(x) === ev, ctrl.stack))
    cv = last(ctrl.stack)
    @test cv isa W.ConfirmView && cv.title == string("Merge ", it.ref, "?")
    @test any(n -> occursin("create a merge commit", n) &&
                   occursin("3 commits into master", n), split(cv.note, '\n'))
    @test any(n -> occursin("Merge pull request #7", n), split(cv.note, '\n'))
    @test any(n -> occursin("ready to merge", n), split(cv.note, '\n'))
    # The headline whole, under its label - wrapped by the box, never cut.
    @test W.noterow("headline", "Merge pull request #7 from o/b") in split(cv.note, '\n')
    @test occursin("esc goes back to the message", cv.hint)
    # And `esc` goes back to it with the words still in it. A question that cost
    # you what you had written would be the worse mistake of the two.
    @test W.handle!(cv, 27, ctrl) === :pop
    # By identity and not off the top, which is what `run!` does and what this
    # answer needs: it put the composer back before saying it was finished.
    deleteat!(ctrl.stack, findlast(x -> x === cv, ctrl.stack))
    back = composer(last(ctrl.stack))
    @test back isa W.EditorView && W.text(back) == "Merge pull request #7 from o/b\n\na fix"
    empty!(ctrl.stack); W.push_view!(ctrl, st)

    # A `don't squash` label is the author's own warning. The composer opens on
    # squash all the same - the default is this program's and says so - and the
    # label is red beside it, since that is the mistake it exists to stop; once
    # `^x` has moved off squash it stays, quietly, as the reason the operation
    # is not the usual one. The question before the merge repeats it, in red,
    # when the words are still about to be squashed.
    lit = W.withlabels(it, ["don't squash"])
    put()
    W.merge_action(st, ctrl, lit)
    lv = composer(last(ctrl.stack))
    @test faces(lv.note) == ["squash and merge" => W.THEME.bold,
                             " · labelled don't squash" => W.THEME.blocked]
    @test W.handle!(lv, W.C_X, ctrl) === :ok
    @test faces(lv.note) == ["create a merge commit" => W.THEME.bold,
                             " · labelled don't squash" => W.THEME.dim]
    @test W.handle!(lv, W.C_X, ctrl) === :ok                  # back to squash
    @test W.handle!(lv, W.C_S, ctrl) === :pop
    deleteat!(ctrl.stack, findlast(x -> composer(x) === lv, ctrl.stack))
    lc = last(ctrl.stack)
    @test lc isa W.ConfirmView && faceon(W.THEME.blocked, lc.note)
    @test any(n -> occursin("squash and merge · labelled don't squash · 3 commits", n),
              split(lc.note, '\n'))
    empty!(ctrl.stack); W.push_view!(ctrl, st)
    # The label is a sentence somebody typed into a settings page, so it is
    # read as one: case, the apostrophe's spelling and "do not" all mean it.
    @test W.nosquash_label(["DON'T SQUASH"]) && W.nosquash_label(["don\u2019t squash"]) &&
          W.nosquash_label(["Do Not Squash"]) && !W.nosquash_label(["bug", "squash"])
    # And without the label, nothing on the line hints that there could be one.
    @test !occursin("labelled", ev.note)

    # A rebase has no message at all - GitHub answers with two empty strings for
    # one even where it is allowed, because the commits are replayed as they
    # were written. So the composer empties, says why, and lets `^s` through.
    put(methods = ["REBASE"])
    W.handle!(st, Int('M'), ctrl)
    rv = composer(last(ctrl.stack))
    @test isempty(W.text(rv)) && rv.allow_empty
    @test occursin("no message to write", rv.note)
    # One way to merge is no choice, so `tab` is not bound at all.
    @test rv.cycle === nothing
    @test !occursin("^x cycles", unstyled(frame(rv, 90, 20)))
    @test !occursin("^x:", rv.note)
    # Onto and not into, in the composer and in the question alike: a rebase is
    # the one operation that makes no commit on the base branch.
    @test occursin("3 commits onto master", rv.note)
    @test W.handle!(rv, W.C_S, ctrl) === :pop         # nothing written, and allowed
    deleteat!(ctrl.stack, findlast(x -> composer(x) === rv, ctrl.stack))
    rc = last(ctrl.stack)
    @test any(n -> occursin("3 commits onto master", n), split(rc.note, '\n'))
    @test any(n -> occursin("replayed as they were written", n), split(rc.note, '\n'))
    @test !any(n -> occursin("“", n), split(rc.note, '\n'))       # there is no message to quote
    empty!(ctrl.stack); W.push_view!(ctrl, st)

    # What GitHub would refuse is said instead of attempted, because a refusal
    # arrives after the message has been written rather than instead of it.
    for (state, said) in (("MERGED", "is already merged"), ("CLOSED", "is closed"))
        put(state = state)
        W.handle!(st, Int('M'), ctrl)
        @test length(ctrl.stack) == 1 && occursin(said, st.status)
    end
    put(methods = String[])
    W.handle!(st, Int('M'), ctrl)
    @test length(ctrl.stack) == 1 && occursin("no way to merge", st.status)
    # A pull request in a stack - the bottom one too - is merged through the
    # stack, and GitHub is where that is done: the composer
    # still opens on GitHub's message, says so, and `^s` copies it there
    # rather than sending anything.
    # GitHub calls such a one MERGEABLE and CLEAN.
    put(stack = true)
    @test W.Events.merge_state(it.url).stack
    out = IOBuffer()
    sctrl = W.Controller(W.HeldTerminal(IOBuffer(), out)); W.push_view!(sctrl, st)
    W.handle!(st, Int('M'), sctrl)
    sev = composer(last(sctrl.stack))
    @test sev isa W.EditorView && occursin("\nin a stack", sev.note) &&
          occursin("^s copies this to paste there", sev.note)
    W.handle!(sev, W.C_X, sctrl)                     # and keeps saying so
    @test occursin("\nin a stack", sev.note)
    @test W.handle!(sev, W.C_S, sctrl) === :pop
    @test occursin("via its stack on GitHub", st.status)
    pop!(sctrl.stack)
    @test occursin(W.Base64.base64encode(W.text(sev)), String(take!(out)))
    # A merge GitHub refuses keeps the message: `r` is the composer again
    # with it, `y` copies it.
    put()
    ms = W.Events.merge_state(it.url)
    W.merge_failed(st, sctrl, it, ms, "SQUASH", "my words", "HTTP 405: no")
    q = last(sctrl.stack)
    @test q isa W.ConfirmView && occursin("HTTP 405: no", q.note)
    @test W.handle!(q, Int('y'), sctrl) === :pop && st.status == "copied the message"
    @test occursin(W.Base64.base64encode("my words"), String(take!(out)))
    pop!(sctrl.stack)
    W.merge_failed(st, sctrl, it, ms, "SQUASH", "my words", "HTTP 405: no")
    W.handle!(last(sctrl.stack), Int('r'), sctrl)
    deleteat!(sctrl.stack, findfirst(x -> x isa W.ConfirmView, sctrl.stack))
    @test W.text(composer(last(sctrl.stack))) == "my words"

    # An issue has nothing to merge, and neither has an adopted branch.
    iss = findfirst(x -> x.url == fixture_item("an issue").url, st.items)
    if iss !== nothing
        st.sel = iss
        W.handle!(st, Int('M'), ctrl)
        @test length(ctrl.stack) == 1 && occursin("not a pull request", st.status)
    end
    empty!(ctrl.stack)
end

@testset "⌥q rewraps a commit message and leaves what is laid out alone" begin
    long = "x"^60
    # Prose is filled to 72, greedily, and the headline is not touched however
    # long it is: filled, half of it would be the body.
    head = "a headline that is much longer than seventy-two columns, and stays so"^2
    @test W.rewrap_message(string(head, "\n\nshort\nlines\njoined")) ==
          string(head, "\n\nshort lines joined")
    @test W.rewrap_message("h\n\n" * join(fill("word", 20), ' ')) ==
          "h\n\n" * join(fill("word", 14), ' ') * "\n" * join(fill("word", 6), ' ')
    # A word too long for the line is a line of its own, not broken.
    url = "https://example.com/" * "a"^80
    @test W.rewrap_message("h\n\nsee $url here") == "h\n\nsee\n$url\nhere"
    # A list item hangs under its own text; an unindented line after one is
    # more of it, as Markdown reads it; a new marker is a new item.
    @test W.rewrap_message("h\n\n* $long more words\n* b\n  c\nd\n12. e") ==
          "h\n\n* $long more\n  words\n* b c d\n12. e"
    # A quote is filled inside its marker.
    @test W.rewrap_message("h\n\n> $long more words\n> and") ==
          "h\n\n> $long more\n> words and"
    # Laid out by hand, each line as it was: indented, fenced, a rule, a
    # table, a `#` line - and the trailers, however long.
    laid = join(["h", "", "prose", "    code   as  is", "", "```", "$long $long", "```",
                 "| a | b |", "# not stripped by the API", "", "---------", "",
                 "Co-authored-by: $long <a@b.c>", "Signed-off-by: x <y@z>"], '\n')
    @test W.rewrap_message(laid) == laid
    # A last paragraph that only starts like a trailer is prose.
    @test W.rewrap_message("h\n\nNote: this\nis prose") == "h\n\nNote: this is prose"
    # Filling twice is filling once.
    m = "h\n\n* $long a b c d e f\n\n> $long a b c\n\n$long $long $long"
    @test W.rewrap_message(W.rewrap_message(m)) == W.rewrap_message(m)

    # The key is the merge composer's, through `reflow`, and leaves the cursor
    # by the character it was at.
    ctrl = W.Controller()
    ev = W.EditorView("Merge r#1", "", identity; reflow = true,
                      initial = "h\n\nshort\nlines joined")
    @test occursin("⌥q rewraps", ev.hint)
    ev.buf.row = 4; ev.buf.col = 1                       # before `lines`
    @test W.handle!(ev, W.K_ALT | Int('q'), ctrl) === :ok
    @test W.text(ev) == "h\n\nshort lines joined"
    @test (ev.buf.row, ev.buf.col) == (3, 7)
    @test ev.status == "rewrapped at 72"
    W.handle!(ev, W.K_ALT | Int('q'), ctrl)
    @test ev.status == "already wrapped at 72"
    # A comment is Markdown GitHub breaks at every newline: no key there.
    cv = W.EditorView("Comment on r#1", "", identity; initial = "short\nlines")
    @test !occursin("⌥q", cv.hint)
    W.handle!(cv, W.K_ALT | Int('q'), ctrl)
    @test W.text(cv) == "short\nlines"
end

@testset "the merge composer says whose name goes on the commit" begin
    # No field of the API says. GitHub uses the account's primary email, which
    # is readable for nobody else, so the answer is the last commit GitHub
    # itself wrote for them on the branch - and anything else is a guess.
    url = "https://github.com/o/r/pull/9"
    ms = W.Events.merge_info(id = "PR_9", methods = ["SQUASH", "MERGE", "REBASE"],
                             author = ("opener", "U_a", "Open Er", ""),
                             viewer = ("me", "U_v", "", ""))
    node(name, email, by) = Dict("author" => Dict("name" => name, "email" => email),
                                 "committer" => Dict("email" => by))
    commit(name, email, login) = Dict("commit" => Dict("author" => Dict(
        "name" => name, "email" => email, "user" => Dict("login" => login))))
    cached(a, v) = W.cache_put(string("mergeauthors:", url), Dict("resource" => Dict(
        "commits" => Dict("nodes" => [commit("op", "op@laptop", "opener"),
                                      commit("op", "op@laptop", "opener"),
                                      commit("Co", "co@x", "co")]),
        "baseRef" => Dict("target" => Dict("a" => Dict("nodes" => a),
                                           "v" => Dict("nodes" => v))))))
    cached([node("op", "op@laptop", "op@laptop"), node("Open Er", "primary@x", "noreply@github.com")],
           [])
    au = W.Events.merge_authors(url, ms)
    # A squash is the opener's, by GitHub's last choice for them and not by the
    # email their own commits carry; the name is their profile's.
    @test W.merge_author_line(au, "SQUASH") == W.noterow("author", "Open Er <primary@x>")
    # A merge commit is whoever merges it. Nothing to go on is a name with no
    # email - the login, without a profile name - and not an invented one.
    @test W.merge_author_line(au, "MERGE") == W.noterow("author", "me")
    # A rebase keeps every commit's own, each once.
    @test W.merge_author_line(au, "REBASE") == W.noterow("authors", "op <op@laptop>, Co <co@x>, as committed")
    # Their own pushes and no commit by GitHub: an email of theirs, said as a guess.
    cached([node("op", "op@laptop", "op@laptop")], [node("Me", "me@desk", "me@desk")])
    au = W.Events.merge_authors(url, ms)
    @test W.merge_author_line(au, "SQUASH") == W.noterow("author", "Open Er, probably <op@laptop>")
    @test W.merge_author_line(au, "MERGE") == W.noterow("author", "me, probably <me@desk>")
    # A noreply address on their commits is their git's setting and says
    # nothing about GitHub's choice, so a public profile email comes before it -
    # and an email their commits carry comes before that, the public one not
    # being the primary either (libuv#5492; julia#65524).
    msp = W.Events.merge_info(id = "PR_9", methods = ["SQUASH"], viewer = ms.viewer,
                              author = ("opener", "U_a", "Open Er", "pub@x"))
    cached([node("op", "1+op@users.noreply.github.com", "x")], [])
    @test W.merge_author_line(W.Events.merge_authors(url, msp), "SQUASH") ==
          W.noterow("author", "Open Er, probably <op@laptop>")
    W.cache_put(string("mergeauthors:", url), Dict("resource" => Dict(
        "commits" => Dict("nodes" => [commit("op", "1+op@users.noreply.github.com", "opener")]),
        "baseRef" => Dict("target" => Dict("a" => Dict("nodes" => []))))))
    @test W.merge_author_line(W.Events.merge_authors(url, msp), "SQUASH") ==
          W.noterow("author", "Open Er, probably <pub@x>")
    @test W.merge_author_line(W.Events.merge_authors(url, ms), "SQUASH") ==
          W.noterow("author", "Open Er, probably <1+op@users.noreply.github.com>")
    cached([node("op", "op@laptop", "op@laptop")], [node("Me", "me@desk", "me@desk")])
    au = W.Events.merge_authors(url, ms)
    # It is the composer's last note line, rewritten with the operation.
    note = W.merge_head(ms, "SQUASH", String[], au)
    @test occursin("squash and merge", note) &&
          endswith(String(note), string("\n", W.noterow("author", "Open Er, probably <op@laptop>")))
    @test endswith(String(W.merge_head(ms, "MERGE", String[], au)),
                   string("\n", W.noterow("author", "me, probably <me@desk>")))
    # A merge state without the people in it - a cache entry from before they
    # were asked for - asks nothing, and says nothing.
    @test isempty(W.Events.merge_authors(url, W.Events.merge_info(id = "PR_9")))
    @test !occursin("author", W.merge_head(ms, "SQUASH"))
end

@testset "a commit message is one thing to write and two to send" begin
    # GitHub stores a headline and a body; git has always taken both from one
    # text split at the first blank line, which is what anybody actually writes.
    @test W.merge_split("just a headline") == ("just a headline", "")
    @test W.merge_split("head\n\nbody\n\nmore") == ("head", "body\n\nmore")
    @test W.merge_split("") == ("", "")
    # A single newline is not the separator - it is a wrapped headline, which is
    # git's reading of the same bytes.
    @test W.merge_split("head\nstill head") == ("head\nstill head", "")
    @test W.merge_split("  head  \n\n  body  ") == ("head", "body")

    # And the note is `mergeStateStatus`, which knows more than `mergeable`
    # does: nothing conflicts here and it still cannot be merged.
    ms(; status = "CLEAN", mergeable = "MERGEABLE", draft = false, stack = false,
       review = "", unresolved = 0, threads_rule = "", checks_failing = 0, checks_waiting = 0) =
        (draft = draft, status = status, mergeable = mergeable, base = "main", stack = stack,
         review = review, unresolved = unresolved, threads_rule = threads_rule,
         checks_failing = checks_failing, checks_waiting = checks_waiting)
    @test W.merge_note(ms()) == "clean"
    @test W.merge_note(ms(status = "BEHIND")) == "behind main"
    @test startswith(W.merge_note(ms(status = "BLOCKED")), "blocked")
    @test occursin("conflicts with main", W.merge_note(ms(status = "DIRTY")))
    @test W.merge_note(ms(status = "UNSTABLE")) == "mergeable"   # the checks row says the checks
    @test occursin("draft", W.merge_note(ms(draft = true)))
    # GitHub calls the bottom of a stack CLEAN, and refuses it all the same.
    @test W.merge_note(ms(stack = true)) == "via stack"
    # `UNKNOWN` is GitHub still working it out, which it does lazily on being
    # asked - so `mergeable` is the second opinion rather than nothing at all.
    @test W.merge_note(ms(status = "UNKNOWN")) == "mergeable"
    @test occursin("conflicts", W.merge_note(ms(status = "UNKNOWN",
                                                mergeable = "CONFLICTING")))
    @test W.merge_note(ms(status = "UNKNOWN", mergeable = "UNKNOWN")) == "computing"
    # The composer and the question say the same answer as a sentence: under
    # a title that says "Merge", a word alone left out what it was about.
    @test startswith(W.merge_reason(ms()), "ready to merge — no conflicts")
    @test startswith(W.merge_reason(ms(status = "BEHIND")), "behind main — ")
    @test startswith(W.merge_reason(ms(status = "DIRTY")), "conflicts with main — ")
    @test occursin("not required are failing", W.merge_reason(ms(status = "UNSTABLE")))
    @test W.merge_reason(ms(status = "UNKNOWN")) == "mergeable — no conflicts"
    @test startswith(W.merge_reason(ms(stack = true)), "in a stack")
    @test occursin("still working out", W.merge_reason(ms(status = "UNKNOWN", mergeable = "UNKNOWN")))
    # BLOCKED, and every reason there is a sign of, since GitHub does not
    # say which: one on the line, several as a list, none as what was looked
    # at - and found clear, which is most often GitHub not having caught up.
    blocked(; kw...) = W.merge_reason(ms(; status = "BLOCKED", kw...))
    @test occursin("all look clear", blocked()) && occursin("ask again", blocked())
    @test blocked(review = "CHANGES_REQUESTED") == "blocked — changes requested"
    @test blocked(review = "REVIEW_REQUIRED") == "blocked — a review is required"
    @test blocked(checks_failing = 2) == "blocked — 2 required checks failing"
    @test blocked(checks_waiting = 1) == "blocked — 1 required check not finished"
    # Conversations under classic protection, whose setting cannot be read,
    # are a reason all the same - libuv/libuv's #5497 was blocked by one
    # unresolved thread and nothing else - and not where a ruleset says they
    # need not be resolved.
    @test blocked(unresolved = 1) == "blocked — 1 unresolved conversation"
    @test blocked(unresolved = 2, threads_rule = "yes") == "blocked — 2 unresolved conversations"
    @test occursin("all look clear", blocked(unresolved = 2, threads_rule = "no"))
    @test blocked(review = "CHANGES_REQUESTED", unresolved = 2, checks_failing = 1) ==
          "blocked — GitHub does not say which of these:\n  • changes requested\n" *
          "  • 1 required check failing\n  • 2 unresolved conversations"
    # The pane has one row, so a list there is a comma-separated one.
    @test W.merge_note(ms(status = "BLOCKED", review = "REVIEW_REQUIRED", unresolved = 1)) ==
          "blocked — a review is required, 1 unresolved conversation"
    @test W.merge_note(ms(status = "BLOCKED")) == "blocked — by nothing this can see"
    # The required checks, by name at the worse of their runs - a check that
    # ran for two events is one requirement - and a check a ruleset requires
    # that has not reported at all is waiting, which GitHub lists nowhere.
    run(name, status, conclusion; req = true) = Dict{String,Any}(
        "name" => name, "status" => status, "conclusion" => conclusion, "isRequired" => req)
    stat(ctx, state; req = true) = Dict{String,Any}("context" => ctx, "state" => state,
                                                    "isRequired" => req)
    resp(nodes) = Dict{String,Any}("tip" => Dict{String,Any}("nodes" => [Dict{String,Any}(
        "commit" => Dict{String,Any}("statusCheckRollup" => Dict{String,Any}(
            "contexts" => Dict{String,Any}("nodes" => nodes))))]))
    @test W.Events.required_checks(resp([
        run("labels", "COMPLETED", "SUCCESS"), run("labels", "COMPLETED", "FAILURE"),
        run("typos", "IN_PROGRESS", nothing), run("lint", "COMPLETED", "FAILURE"; req = false),
        stat("Launch", "PENDING"), stat("buildkite", "ERROR"),
        stat("optional", "FAILURE"; req = false)]), ["Launch", "never ran", "optional"]) == (2, 3)
    @test W.Events.required_checks(Dict{String,Any}(), String[]) == (0, 0)
    # Off the wire and back out of the cache in the same shape; an entry from
    # before the fields were asked for is a block with nothing seen.
    sh = W.Events._merge_shape(Dict{String,Any}("id" => "x", "oid" => "", "state" => "OPEN",
        "mergeable" => "MERGEABLE", "status" => "BLOCKED", "base" => "v1.x", "commits" => 1,
        "review" => "REVIEW_REQUIRED", "unresolved" => 3, "threads_rule" => "yes",
        "checks_failing" => 1, "checks_waiting" => 2))
    @test (sh.review, sh.unresolved, sh.threads_rule, sh.checks_failing, sh.checks_waiting) ==
          ("REVIEW_REQUIRED", 3, "yes", 1, 2)
    old = W.Events._merge_shape(Dict{String,Any}("id" => "x", "oid" => "", "state" => "OPEN",
        "mergeable" => "MERGEABLE", "status" => "BLOCKED", "base" => "v1.x", "commits" => 1))
    @test (old.review, old.unresolved, old.threads_rule, old.checks_failing) == ("", 0, "", 0)
end
