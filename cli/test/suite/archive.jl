# Work leaving without being deleted, and local work arriving: archive,
# adoption, and the branch list that is the second lens on a worktree.

@testset "archive lets work leave without deleting it" begin
    keept = W.LOCAL[]; W.LOCAL[] = fresh_local()
    before = read(W.localfile(), String)
    try
        st = mkstate()
        ctrl = W.Controller(); ctrl.running = true
        # The four selections this testset moves between: the default, which is
        # today's awake work, open or closed; that plus what has been filed; the
        # filed work on its own, which is what taking the base off asks for; and
        # everything.
        awake, filed = W.Filters(), W.Filters(show = Set([W.NOT_DONE, :filed]))
        only, all_ = W.Filters(show = Set([:filed])), W.everything()
        n(f) = (st.filters = deepcopy(f); W.refilter!(st); length(st.items))
        # Filed work is what the one in the middle adds, so the count of it is
        # the difference the box makes - and it is also the whole of what the
        # third one holds, since the box adds the same rows either way.
        nfiled() = (W.refilter!(st);
                    count(x -> W.filed_of(x, W.Marks(st)), st.items))
        a0, all0 = n(awake), n(all_)
        @test n(filed) == a0 && n(only) == 0
        n(awake)
        # An open one: the opening list has the closed news in it now, and a
        # closed row that is filed is held out twice - it would need `done`
        # beside `filed` - which is not the axis this testset is about.
        st.sel = findfirst(x -> W.over_of(x) === :open, st.items)
        it = st.items[st.sel]

        W.handle!(st, Int('x'), ctrl)
        @test st.status == string("archived ", it.ref)     # and not clobbered
        # Archiving is a mark of its own - when you filed it - and not a snooze:
        # a snooze is a wake time, and has nothing to say about never.
        @test W.get_field(it.url, "archived") !== nothing
        @test W.get_field(it.url, "snooze") === nothing
        # Out of the base list, and into the one that is a record. Everything
        # is everything, so it is unchanged.
        @test n(awake) == a0 - 1
        @test n(filed) == a0
        @test n(only) == 1
        @test n(all_) == all0
        n(filed)
        @test nfiled() == 1
        # Where the item's facts are, with the way back out. Read across the
        # wrap: the row carries the date, how long ago, and the hint, and at
        # this width the hint is on the row under it.
        lines = replace(unstyled(join(W.meta_lines(st, it, 50), " ")), r"\s+" => " ")
        @test occursin("archived", lines) && occursin("takes it back out", lines)

        # Filing it is the end of looking at it, so it is stamped done the way
        # a snooze is. It is *not* an answer about whether the thing has moved:
        # if it does, it is unread again and still filed - two axes, and no
        # precedence between them.
        @test W.done_at(it.url) !== nothing
        @test W.filed_of(it, W.Marks(st))
        @test W.seen_of(it, W.Marks(st)) === :done
        # And undoing it puts the stamp back to whatever was there, which for
        # something never read is nothing at all - the same shape every other
        # undo of a mark has.
        W.handle!(st, Int('z'), ctrl)
        @test W.get_field(it.url, "archived") === nothing
        @test W.done_at(it.url) === nothing
        # Back in, from the list it came out of: the filed list is empty now,
        # and `x` acts on the row under the cursor.
        n(awake)
        st.sel = findfirst(x -> x.url == it.url, st.items)
        W.handle!(st, Int('x'), ctrl)
        @test W.done_at(it.url) !== nothing
        n(filed)
        @test [x.url for x in st.items if W.filed_of(x, W.Marks(st))] == [it.url]

        # A toggle, and undoable either way. The filed row is one of many in
        # this list rather than the whole of it, so the cursor is put on it -
        # `x` acts on the row under the cursor, here as everywhere.
        st.sel = findfirst(x -> x.url == it.url, st.items)
        W.handle!(st, Int('x'), ctrl)
        @test occursin("back out", st.status)
        @test W.get_field(it.url, "archived") === nothing
        W.handle!(st, Int('z'), ctrl)
        @test W.get_field(it.url, "archived") !== nothing
        W.handle!(st, Int('x'), ctrl)

        # Nothing written about it is lost - archiving is not deleting.
        W.set_fields(it.url, ["note" => "why this ended"])
        W.handle!(st, Int('x'), ctrl)
        @test W.get_field(it.url, "note") == "why this ended"
    finally
        write(W.localfile(), before)
        W.LOCAL[] = keept
    end

    # A merge is news until it has been read, and only then is it filing.
    root = mktempdir(); main = joinpath(root, "m"); mkpath(main)
    g(a...) = W.git(main, a...)
    g("init", "--quiet", "--initial-branch=master", ".")
    g("config", "user.email", "me@e.com"); g("config", "user.name", "Me")
    write(joinpath(main, "a"), "x"); g("add", "a"); g("commit", "--quiet", "-m", "base")
    bare = joinpath(root, "o.git"); g("init", "--quiet", "--bare", bare)
    g("remote", "add", "origin", bare); g("push", "--quiet", "-u", "origin", "master")
    g("checkout", "--quiet", "-b", "landed"); write(joinpath(main, "a"), "l")
    g("commit", "--quiet", "-am", "landed work")
    g("checkout", "--quiet", "master"); g("merge", "--quiet", "--no-ff", "-m", "m", "landed")
    g("push", "--quiet", "origin", "master")
    g("checkout", "--quiet", "-b", "inflight"); write(joinpath(main, "a"), "i")
    g("commit", "--quiet", "-am", "wip"); g("checkout", "--quiet", "master")

    # However the work got there - merge, squash or rebase - every commit being
    # in the base is what says it landed.
    @test W.merged_here(main, "landed")
    @test !W.merged_here(main, "inflight")
    @test !W.merged_here(main, "")
    @test !W.merged_here(main, "landed"; base = "no-such-base")

    keept = W.LOCAL[]; W.LOCAL[] = joinpath(root, "local.toml")
    write(W.localfile(), "")
    before = read(W.localfile(), String)
    try
        W.register_repo!("o/m", main)
        for b in ("landed", "inflight")
            W.set_fields(W.localurl("o/m", b), ["adopted" => "2026-09-02"])
        end
        its = Dict(x.ref => x for x in W.local_items())
        @test its["m#landed"].state == "MERGED"
        @test isempty(its["m#inflight"].state)
        @test W.isdone(its["m#landed"]) && !W.isdone(its["m#inflight"])
        # An unknown state is not a closed one: a facts.json written before the
        # field existed must not offer to archive the whole dashboard.
        @test !W.isdone(W.Item(url = "u", ref = "r#1", repo = "a/b", number = 1, title = "t"))

        st = W.BState(vcat(W.loaditems(), collect(values(its))), "worklog")
        l = its["m#landed"]
        says() = unstyled(join([x for x in W.meta_lines(st, l, 50)
                                if occursin("state", x) || occursin("why", x)], " "))
        # Merged and not yet looked at is news - a merge you did not do is
        # exactly the thing to be told about, so it stays in the unread lane.
        # Unread is `seen_of`: no done stamp, or one from before it moved;
        # the `why` row says so, and the state row says the state and no
        # more - the filing is `x`, named in the footer, not offered on
        # every closed row.
        @test occursin("why       unread", says())
        @test occursin("state     merged", says()) && !occursin("archives", says())
        # Read, and it is still nothing but the state; filing is never done
        # silently.
        W.set_done(l.url, "2026-12-31T00:00:00Z"); st.done = W.field_marks(W.load_marks(), "done")
        @test occursin("state     merged", says()) && !occursin("archives", says())
        @test W.get_field(l.url, "snooze") === nothing

        # A merge you pushed yourself is not news at all, and the state row
        # says whose the merge was.
        mine = W.Item(url = "u1", ref = "m#1", repo = "o/m", number = 1, title = "t",
                      state = "MERGED", merged_by = W.login())
        theirs = W.Item(url = "u2", ref = "m#2", repo = "o/m", number = 2, title = "t",
                        state = "MERGED", merged_by = "someone-else")
        old = W.Item(url = "u3", ref = "m#3", repo = "o/m", number = 3, title = "t",
                     state = "MERGED")
        @test W.mergedbyme(mine)
        # Not known to have been merged by you reads as not yours, which is the
        # way round that leaves an upgrade offering nothing new.
        @test !W.mergedbyme(theirs) && !W.mergedbyme(old)
        @test !W.mergedbyme(W.Item(url = "u4", ref = "m#4", repo = "o/m", number = 4,
                                   title = "t", merged_by = W.login()))
        st2 = W.BState(vcat(W.loaditems(), [mine, theirs, old]), "worklog")
        line(x) = unstyled(join([r for r in W.meta_lines(st2, x, 50)
                                 if occursin("state", r) || occursin("why", r)], " "))
        @test occursin("you merged it", line(mine)) && !occursin("archives", line(mine))
        @test occursin("why       unread", line(theirs)) && !occursin("you merged it", line(theirs))
        @test occursin("why       unread", line(old)) && !occursin("you merged it", line(old))
    finally
        write(W.localfile(), before)
        W.LOCAL[] = keept
    end
end

@testset "adoption is explicit, and guarded" begin
    # `gh pr checkout` leaves other people's branches in your checkout, so
    # opening a terminal in one must not quietly claim their work. The guard is
    # one question: is there a commit of yours on it?
    root = mktempdir(); main = joinpath(root, "main"); mkpath(main)
    g(a...) = W.git(main, a...)
    g("init", "--quiet", "--initial-branch=master", ".")
    g("config", "user.email", "me@example.com"); g("config", "user.name", "Me")
    write(joinpath(main, "a"), "x"); g("add", "a"); g("commit", "--quiet", "-m", "base")
    bare = joinpath(root, "o.git"); g("init", "--quiet", "--bare", bare)
    g("remote", "add", "origin", bare); g("push", "--quiet", "-u", "origin", "master")

    g("checkout", "--quiet", "-b", "mine"); write(joinpath(main, "a"), "m")
    g("commit", "--quiet", "-am", "my work")
    g("checkout", "--quiet", "master"); g("checkout", "--quiet", "-b", "theirs")
    write(joinpath(main, "a"), "t")
    g("-c", "user.email=s@e.example", "-c", "user.name=S", "commit", "--quiet",
      "-am", "their work")
    g("checkout", "--quiet", "master"); g("checkout", "--quiet", "-b", "joint")
    write(joinpath(main, "a"), "j")
    g("-c", "user.email=s@e.example", "-c", "user.name=S", "commit", "--quiet",
      "-am", "joint\n\nCo-authored-by: Me <me@example.com>")
    g("checkout", "--quiet", "master")

    ids = W.git_ids(main, "mylogin")
    @test "me@example.com" in ids && "me" in ids && "mylogin" in ids
    @test W.default_base(main) == "origin/master"
    @test W.mine_on_branch(main, "mine", ids)
    @test !W.mine_on_branch(main, "theirs", ids)
    # Co-authored counts: a commit you wrote with someone else is work you did,
    # and the trailer is the only record of it.
    @test W.mine_on_branch(main, "joint", ids)
    # Nothing on the branch, nothing to own.
    @test !W.mine_on_branch(main, "master", ids)
    # Every uncertainty refuses, because this only ever grants adoption.
    @test !W.mine_on_branch(main, "mine", String[])
    @test !W.mine_on_branch(main, "", ids)
    @test !W.mine_on_branch(main, "mine", ids; base = "no-such-base")
    # The tip's subject rides along, since it is the only title a branch has.
    bs = Dict(b.name => b for b in W.branches("a/b", main))
    @test bs["mine"].subject == "my work"

    # The key is repo and branch, not the worktree: a branch with no worktree
    # is exactly the case adoption is for.
    @test W.localurl("a/b", "x/y") == "local:a/b#x/y"
    @test W.localparts("local:a/b#x/y") == ("a/b", "x/y")
    @test W.localref("a/b", "x/y") == "b#x/y"
    @test W.islocal("local:a/b#c") && !W.islocal("https://github.com/a/b/pull/1")

    # The link an adopted branch carries is its compare page, where the pull
    # request is opened from - not the `local:` key, which is a url nowhere.
    # The base is the project's default branch, bare; the head is bare when
    # the branch went to the project and `owner:branch` when it went to a fork.
    g("remote", "set-url", "origin", "git@github.com:Me/proj.git")
    g("remote", "add", "up", "https://github.com/Org/proj")
    @test W.remote_repos(main) == Dict("origin" => "Me/proj", "up" => "Org/proj")
    @test W.compare_link(main, "Org/proj", "mine", "origin/mine") ==
          "https://github.com/Org/proj/compare/master...Me:mine?expand=1"
    @test W.compare_link(main, "Org/proj", "mine", "up/mine") ==
          "https://github.com/Org/proj/compare/master...mine?expand=1"
    @test W.compare_link(main, "org/proj", "x/y", "") ==
          "https://github.com/org/proj/compare/master...x/y?expand=1"
    g("remote", "remove", "up"); g("remote", "set-url", "origin", bare)
    @test W.weblink(W.Item(url = "local:a/b#x", ref = "b#x", repo = "a/b", number = 0,
                           title = "t", web = "https://example.invalid/c")) ==
          "https://example.invalid/c"
    @test W.weblink(W.Item(url = "https://example.invalid/pr/1", ref = "a#1", repo = "a/b",
                           number = 1, title = "t")) == "https://example.invalid/pr/1"

    keept = W.LOCAL[]; W.LOCAL[] = joinpath(root, "local.toml")
    write(W.localfile(), "")
    state = read(W.localfile(), String)
    try
        W.register_repo!("o/main", main)
        items = W.loaditems()
        st = W.BState(items, "worklog")
        ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
        n0 = length(st.all)
        W.handle!(st, Int('"'), ctrl)
        v = last(ctrl.stack)
        W.handle!(v, (W.K_SHIFT | 9), ctrl)
        @test v.mode === :branches
        pick(n) = (v.bsel = findfirst(b -> b.name == n, v.brows))

        # `a` is asking for it, which is the deliberate act the guard requires -
        # so it works on someone else's branch too.
        pick("theirs"); W.handle!(v, Int('a'), ctrl)
        @test occursin("adopted", v.status)
        W.handle!(v, Int('a'), ctrl)                    # and toggles back
        @test occursin("released", v.status)

        pick("mine"); W.handle!(v, Int('a'), ctrl)
        @test v.status == "adopted main#mine"
        u = W.localurl("o/main", "mine")
        @test W.get_field(u, "adopted") !== nothing
        @test length(st.all) == n0 + 1
        it = first(x for x in st.all if W.islocal(x))
        # The tip's subject is its title, and it joins the branch list.
        @test it.ref == "main#mine" && it.title == "my work"
        @test it.lane == "local" && !it.is_pr && it.branch == "mine"
        @test W.branch_index(st.all).byname[("o/main", "mine")].url == u
        # The row it came from now carries it, so `a` reads as a toggle.
        @test v.brows[findfirst(b -> b.name == "mine", v.brows)].item !== nothing

        # Undone, it stops being an item and stops being adopted.
        W.handle!(st, Int('z'), ctrl)
        @test occursin("undid", st.status)
        @test W.get_field(u, "adopted") === nothing
        @test count(W.islocal, st.all) == 0

        # Whatever was written about it outlives the release: deciding the work
        # is not yours does not undo a note.
        W.handle!(v, Int('a'), ctrl)                    # re-adopt
        W.set_fields(u, ["note" => "keep me"])
        W.handle!(v, Int('a'), ctrl)                    # release
        @test occursin("released", v.status)
        @test W.get_field(u, "adopted") === nothing
        @test W.get_field(u, "note") == "keep me"

        # A branch that already has a pull request is refused: a second item
        # keyed on it would be the same work listed twice.
        pr = fixture_item("yours, open, with a branch and labels")
        fake = W.BranchRow(pr.repo, pr.branch, "", 0, 0, false, "", "", pr)
        @test occursin("pull request already", W.adopt_row(v, fake))
        # A worktree's item may be the one its shell was opened on, which is
        # where a new branch gets made: that says nothing about the branch, so
        # the branch is still adoptable with the shell running in it.
        onpr = W.WorktreeRow("o/main", main, "main", "mine", false, false, 0, 0, "",
                             false, false, pr, W.SessionRow[])
        @test W.adopt_row(v, onpr) == "adopted main#mine"
        @test occursin("released", W.adopt_row(v, onpr))

        # `wl adopt` is `a` from a shell: the branch checked out where it runs,
        # a branch of that checkout by name, or `repo#branch` from anywhere.
        at = DateTime(2026, 9, 24)
        wl(a; items = W.Item[]) = redirect_stdout(devnull) do
            W.adopt_branch(a, at; cwd = main, items = items)
        end
        head = strip(read(`git -C $main branch --show-current`, String))
        @test W.adopt_target("", main) == ("o/main", head)
        @test W.adopt_target("", joinpath(main, ".git")) == ("o/main", head)
        @test W.adopt_target("mine", main) == ("o/main", "mine")
        @test W.adopt_target("main#mine", "/") == ("o/main", "mine")
        @test W.adopt_target("o/main#mine", "/") == ("o/main", "mine")
        @test_throws W.CliError W.adopt_target("", "/")
        @test_throws W.CliError W.adopt_target("nope#mine", "/")
        @test wl("mine") == 0 && W.get_field(u, "adopted") == "2026-09-24"
        @test wl("main#mine") == 0 && W.get_field(u, "adopted") === nothing
        @test_throws W.CliError wl("no-such-branch")
        # The pull request that is the branch's refuses it, as `a` does.
        opened = W.Item(url = "https://github.com/o/main/pull/5", ref = "main#5",
                        repo = "o/main", number = 5, is_pr = true, branch = "mine",
                        title = "t")
        @test_throws W.CliError wl("mine"; items = [opened])
        @test W.get_field(u, "adopted") === nothing
        # And a detached head has no branch to adopt.
        det = W.BranchRow("o/main", "", "", 0, 0, false, "", "", nothing)
        @test occursin("no branch", W.adopt_row(v, det))

        # Working in something is a deliberate enough act to claim it - but
        # only your own work, which is what the guard is between.
        if W.mux_bin() === nothing
            @info "no tmux; skipping the automatic adoption test"
        else
            for br in ("mine", "theirs")
                W.set_fields(W.localurl("o/main", br), ["adopted" => nothing])
            end
            for br in ("mine", "theirs")
                g("worktree", "add", "--quiet", joinpath(root, "wt-" * br), br)
            end
            W.worktree_reload!(v)
            v.mode = :worktrees
            for br in ("mine", "theirs")
                v.sel = findfirst(r -> r.name == "wt-" * br, v.rows)
                W.handle!(v, Int('t'), ctrl)
                if last(ctrl.stack) isa W.PaneView
                    W.mux_kill(last(ctrl.stack).child.name); pop!(ctrl.stack)
                end
            end
            @test W.get_field(W.localurl("o/main", "mine"), "adopted") !== nothing
            @test W.get_field(W.localurl("o/main", "theirs"), "adopted") === nothing
            # And it is said, rather than done behind the status line.
            v.sel = findfirst(r -> r.name == "wt-mine", v.rows)
            W.worktree_reload!(v)
            @test v.rows[v.sel].item !== nothing
            # Not an agent's work, though: it commits in your name, so a
            # branch it made passes the guard, and was adopted on the next
            # look at its pane. `T` on the row adopts nothing, and neither
            # does `t` while the agent is in the copy.
            g("worktree", "add", "--quiet", "-b", "agentwork", joinpath(root, "wt-agent"), "mine")
            cfg = read(W.USER_CONFIG[], String)
            write(W.USER_CONFIG[], string(cfg, "\n[agent]\ncommand = \"sleep 120\"\n"))
            try
                W.worktree_reload!(v)
                v.sel = findfirst(r -> r.name == "wt-agent", v.rows)
                @test v.rows[v.sel].item === nothing
                W.handle!(v, Int('T'), ctrl)
                answer_agent!(ctrl, nothing)
                @test last(ctrl.stack) isa W.PaneView; pop!(ctrl.stack)
                @test W.get_field(W.localurl("o/main", "agentwork"), "adopted") === nothing
                # The list read its rows as `T` returned, which was before the
                # answer started the agent; a `"` opened again reads them now.
                W.worktree_reload!(v)
                v.sel = findfirst(r -> r.name == "wt-agent", v.rows)
                W.handle!(v, Int('t'), ctrl)
                @test last(ctrl.stack) isa W.PaneView; pop!(ctrl.stack)
                @test W.get_field(W.localurl("o/main", "agentwork"), "adopted") === nothing
                # A copy whose sessions were opened on an item is that item's,
                # whatever the branch in it is called - an agent names the
                # branch it makes, and gh names a fork's `master` - so the row
                # carries it, `h` goes to it, and there is nothing to adopt.
                @test W.goto_item(v, v.rows[v.sel].item) === :ok
                @test v.status == "no pull request on this branch"
                for r in W.session_list()
                    W.wtkey(r.worktree) == W.wtkey(joinpath(root, "wt-agent")) &&
                        W.mux_tag!(r.name; item = pr.ref, url = pr.url)
                end
                W.worktree_reload!(v)
                v.sel = findfirst(r -> r.name == "wt-agent", v.rows)
                @test v.rows[v.sel].item !== nothing && v.rows[v.sel].item.url == pr.url
                @test occursin(pr.ref, unstyled(frame(v, 165, 24)))
                for r in W.session_list()
                    W.wtkey(r.worktree) == W.wtkey(joinpath(root, "wt-agent")) && W.mux_kill(r.name)
                end
                W.worktree_reload!(v)
                v.sel = findfirst(r -> r.name == "wt-agent", v.rows)
                @test v.rows[v.sel].item === nothing
            finally
                write(W.USER_CONFIG[], cfg)
            end
            g("worktree", "remove", "--force", joinpath(root, "wt-agent"))
            g("branch", "--quiet", "-D", "agentwork")
            for br in ("mine", "theirs")
                g("worktree", "remove", "--force", joinpath(root, "wt-" * br))
                W.set_fields(W.localurl("o/main", br), ["adopted" => nothing])
            end
            v.mode = :branches
            W.worktree_reload!(v)
            pick("mine"); W.handle!(v, Int('a'), ctrl)   # adopted, for what follows
            @test occursin("adopted", v.status)
        end

        # Adopted branches come back as items on the next start, and one whose
        # branch has gone is shown rather than dropped - it is still something
        # a note was written on. Stated rather than toggled into place, so this
        # does not depend on how many times `a` has been pressed above.
        pick("mine")
        W.get_field(u, "adopted") === nothing && W.handle!(v, Int('a'), ctrl)
        @test W.get_field(u, "adopted") !== nothing
        # Only this branch's row: `state.toml` is seeded from the real one, so
        # whatever the user has adopted is in this list too and is none of this
        # test's business.
        ours() = [x for x in W.local_items() if x.url == u]
        @test length(ours()) == 1
        g("branch", "-D", "mine")
        gone = ours()
        @test length(gone) == 1 && isempty(gone[1].head_at)   # no tip to date it by
        @test gone[1].title == "mine"          # the name, with no tip to read
    finally
        write(W.localfile(), state)
        W.LOCAL[] = keept
    end
end

@testset "active, the worktrees something is running in" begin
    items = W.loaditems()
    ctrl = W.Controller(); ctrl.running = true
    row(name, kinds...) = W.WorktreeRow("o/r", "/x/" * name, name, name, false, false,
                                        0, 0, "", false, false, nothing,
                                        [W.SessionRow(name * string(k), k, false, false, false, "")
                                         for k in kinds])
    rows = [row("idle"), row("shell", :shell), row("note", :note), row("agent", :agent, :note)]
    v = W.WorktreeView(items, rows, W.BranchRow[], :worktrees, 1, 1, 1, 1, 1, 1, "",
                       nothing, nothing, nothing, nothing, nothing, (0.0, 0, 0), W.Session[], W.WtPlaces())
    W.handle!(v, 9, ctrl)
    @test v.mode === :active
    # A note alone is not work going on.
    @test [r.name for r in W.shown(v)] == ["shell", "agent"]
    out = unstyled(frame(v, 120, 24))
    @test occursin("active", out) && occursin("agent", out) && !occursin("idle", out)
    # No row to make one here: that is the whole list's.
    @test !occursin("+ new worktree", out)
    W.handle!(v, Int('G'), ctrl)
    @test v.asel == 2 && W.currow(v).name == "agent"
    # Its own cursor: the whole list's is where it was.
    @test v.sel == 1
    W.handle!(v, (W.K_SHIFT | 9), ctrl)
    @test v.mode === :worktrees && W.currow(v).name == "idle"
end

@testset "the worktree list: by repo, back and forward, and back to where it was" begin
    items = W.loaditems()
    ctrl = W.Controller(); ctrl.running = true
    row(repo, name) = W.WorktreeRow(repo, "/x/" * name, name, name, false, false, 0, 0,
                                    "", false, false, nothing, W.SessionRow[])
    rows = [row("a/a", "a1"), row("a/a", "a2"), row("a/a", "a3"),
            row("b/b", "b1"), row("b/b", "b2"), row("c/c", "c1")]
    brows = [W.BranchRow(r, n, "", 0, 0, false, "", "", nothing)
             for (r, n) in (("a/a", "x"), ("a/a", "y"), ("b/b", "z"))]
    mk(places) = W.WorktreeView(items, rows, brows, :worktrees, 1, 1, 1, 1, 1, 1, "",
                                nothing, nothing, nothing, nothing, nothing, (0.0, 0, 0),
                                W.Session[], places)
    places = W.WtPlaces()
    v = mk(places)
    name() = (r = W.currow(v); r === nothing ? "+" : r.name)

    # `n` is the head of the next repo, and says which; `N` the head of this
    # one first, then the one before.
    W.handle!(v, Int('j'), ctrl)
    @test name() == "a2"
    W.handle!(v, Int('n'), ctrl)
    @test name() == "b1" && v.status == "b/b"
    W.handle!(v, Int('n'), ctrl)
    @test name() == "c1"
    W.handle!(v, Int('n'), ctrl)                    # the last repo: nowhere
    @test name() == "c1" && occursin("no repo below", v.status)
    W.handle!(v, Int('j'), ctrl)                    # the row that makes one
    @test name() == "+"
    W.handle!(v, Int('N'), ctrl)
    @test name() == "c1"
    W.handle!(v, Int('k'), ctrl)                    # b2
    W.handle!(v, Int('N'), ctrl)
    @test name() == "b1"
    W.handle!(v, Int('N'), ctrl)
    @test name() == "a1"

    # `\`` goes back through the rows the jumps left and went to - not the
    # rows `j` and `k` passed - and `~` forward again.
    W.handle!(v, Int('`'), ctrl)
    @test name() == "b1" && occursin("back to b1", v.status)
    W.handle!(v, Int('`'), ctrl)
    @test name() == "b2"
    W.handle!(v, Int('`'), ctrl)
    @test name() == "+"
    W.handle!(v, Int('~'), ctrl)
    @test name() == "b2" && occursin("forward to b2", v.status)
    # A jump forks the road: forward is gone.
    W.handle!(v, Int('n'), ctrl)
    @test name() == "c1"
    W.handle!(v, Int('~'), ctrl)
    @test occursin("nowhere to go forward", v.status)
    W.handle!(v, Int('`'), ctrl)
    @test name() == "b2"

    # Another list is a move too, and `\`` brings the list back with the row.
    W.handle!(v, 9, ctrl); W.handle!(v, 9, ctrl)
    @test v.mode === :branches
    W.handle!(v, Int('j'), ctrl)
    @test W.currow(v).name == "y"
    W.handle!(v, Int('n'), ctrl)
    @test W.currow(v).name == "z" && v.status == "b/b"
    W.handle!(v, Int('`'), ctrl)
    @test v.mode === :branches && W.currow(v).name == "y"
    W.handle!(v, Int('`'), ctrl)                    # the empty active list
    @test v.mode === :active
    W.handle!(v, Int('`'), ctrl)
    @test v.mode === :worktrees && name() == "b2"

    # What the next `"` opens on: the list and the rows it was left on, by
    # what they are and not where - a worktree made since moves the index.
    W.handle!(v, 9, ctrl); W.handle!(v, 9, ctrl)    # branches, on `y`
    W.handle!(v, 9, ctrl)                           # and back, on b2
    @test places.mode === :worktrees && places.at[:worktrees] == "/x/b2"
    @test places.at[:branches] == "a/a:y"
    pushfirst!(rows, row("a/a", "a0"))
    v2 = W.restore!(mk(places))
    @test v2.mode === :worktrees && W.currow(v2).name == "b2" && v2.sel == 6
    v2.mode = :branches
    @test W.currow(v2).name == "y"
    # The history came with it.
    v = v2; v.mode = :worktrees
    W.handle!(v, Int('`'), ctrl)
    @test v.mode === :branches
    # A click is remembered as a key is.
    v.mode = :worktrees; v.sel = 1
    W.onmouse!(v, W.MouseEvent(:wheeldown, 0, 1, 1, 0), ctrl, 1.0)
    @test places.at[:worktrees] == W.keyat(v, :worktrees) != rows[1].path
    # A row that has gone since: the cursor stays in the list, which says so.
    push!(places.back, W.WtSpot(:worktrees, "/x/gone"))
    W.handle!(v, Int('`'), ctrl)
    @test v.mode === :worktrees && occursin("the row is gone", v.status)
end

@testset "the worktree list: / narrows every list" begin
    # `/` is the browser's list search over the worktrees: a substring of what
    # the row says, the item's title included, typed with every key going to
    # it, and kept by enter or dropped by escape.
    items = W.loaditems()
    ctrl = W.Controller(); ctrl.running = true
    it = W.Item(url = "https://github.com/a/a/pull/7", ref = "a#7", repo = "a/a",
                number = 7, title = "Fix the frobnicator")
    row(repo, name, item = nothing) =
        W.WorktreeRow(repo, "/x/" * name, name, name, false, false, 0, 0,
                      "", false, false, item, W.SessionRow[])
    rows = [row("a/a", "a1"), row("a/a", "a2", it), row("b/b", "b1"), row("b/b", "b2")]
    brows = [W.BranchRow("a/a", n, "", 0, 0, false, "", w, nothing)
             for (n, w) in (("a2", "/x/a2"), ("x", ""))]
    v = W.WorktreeView(items, rows, brows, :worktrees, 1, 1, 1, 1, 1, 1, "",
                       nothing, nothing, nothing, nothing, nothing, (0.0, 0, 0),
                       W.Session[], W.WtPlaces())
    name() = (r = W.currow(v); r === nothing ? "+" : r.name)
    type(s) = foreach(c -> W.handle!(v, Int(c), ctrl), s)
    W.handle!(v, Int('j'), ctrl); W.handle!(v, Int('j'), ctrl)
    @test name() == "b1"
    W.handle!(v, Int('/'), ctrl)
    @test v.typing && W.viewcursor(v, 100, 20) === nothing  # until drawn
    # `b` is a letter of the query here, and no command.
    type("b/")
    @test [r.name for r in W.shown(v)] == ["b1", "b2"] && name() == "b1"
    @test occursin("/b/", unstyled(frame(v, 100, 20))) && W.viewcursor(v, 100, 20)[1] == 20
    # The cursor's row stopped matching: the top of what does.
    W.handle!(v, 127, ctrl); W.handle!(v, 127, ctrl); type("frob")
    @test [r.name for r in W.shown(v)] == ["a2"] && name() == "a2"
    W.handle!(v, 13, ctrl)
    @test !v.typing && occursin("/frob", unstyled(frame(v, 100, 20)))
    # The row that makes one stays below what is left.
    W.handle!(v, Int('j'), ctrl)
    @test name() == "+"
    W.handle!(v, Int('k'), ctrl)
    # The branches are narrowed by the same query.
    W.handle!(v, 9, ctrl); W.handle!(v, 9, ctrl)
    @test v.mode === :branches && isempty(W.shown(v))
    @test occursin("nothing here matches /frob", unstyled(frame(v, 100, 20)))
    W.handle!(v, W.K_SHIFT | 9, ctrl); W.handle!(v, W.K_SHIFT | 9, ctrl)
    # Escape takes the query away first, the cursor staying on its row, and
    # only then the list.
    @test W.handle!(v, 27, ctrl) === :ok
    @test length(W.shown(v)) == 4 && name() == "a2"
    @test W.handle!(v, 27, ctrl) === :pop
    # Escape while typing drops it; `↵` on a branch whose worktree is hidden
    # clears the query to go there.
    W.handle!(v, Int('/'), ctrl); type("zz"); W.handle!(v, 27, ctrl)
    @test !v.typing && length(W.shown(v)) == 4
    W.handle!(v, 9, ctrl); W.handle!(v, 9, ctrl)
    W.handle!(v, Int('/'), ctrl); type("a2"); W.handle!(v, 13, ctrl)
    @test [r.name for r in W.shown(v)] == ["a2"]
    W.handle!(v, 13, ctrl)
    @test v.mode === :worktrees && name() == "a2" && isempty(W.text(v.query))
end

@testset "branches, the second lens" begin
    # Worktrees are places that exist; branches are work that exists without
    # one. Same key, same rows underneath, one `tab` apart.
    items = W.loaditems()
    ctrl = W.Controller(); ctrl.running = true
    shown = W.BState(items, "worklog")
    pr = fixture_item("yours, open, with a branch and labels")

    root = mktempdir()
    main = joinpath(root, "main"); mkpath(main)
    W.git(main, "init", "--quiet", "--initial-branch=master", ".")
    W.git(main, "config", "user.email", "t@example.com")
    W.git(main, "config", "user.name", "t")
    write(joinpath(main, "a.txt"), "one\n")
    W.git(main, "add", "a.txt"); W.git(main, "commit", "--quiet", "-m", "first")
    side = joinpath(root, "side")
    W.git(main, "worktree", "add", "--quiet", "-b", pr.branch, side)
    W.git(main, "branch", "homeless")

    W.LOCAL[] = joinpath(root, "local.toml")
    write(W.localfile(), "")
    try
        W.register_repo!(pr.repo, main)
        v = W.worktree_view(items)
        @test v.mode === :worktrees
        @test length(v.brows) == 3
        # The place column is the difference between the two lists: two of
        # these are checked out and one is only a ref.
        byname = Dict(b.name => b for b in v.brows)
        @test byname[pr.branch].worktree == realpath(side)
        @test isempty(byname["homeless"].worktree)
        @test byname[pr.branch].item !== nothing && byname[pr.branch].item.url == pr.url
        @test byname["homeless"].item === nothing

        # Three, with the ones something is running in between the two.
        @test W.handle!(v, 9, ctrl) === :ok && v.mode === :active
        @test W.handle!(v, 9, ctrl) === :ok && v.mode === :branches
        for (w, h) in ((80, 24), (120, 40), (165, 50))
            ls = split(frame(v, w, h), "\n")
            @test length(ls) == h && all(width(l) == w for l in ls)
        end
        @test occursin("branches", unstyled(frame(v, 120, 24)))
        # The branch list has marks of its own, so it has a legend of its own.
        blegend = unstyled(frame(v, 120, 24))
        @test occursin("checked out somewhere", blegend)
        @test !occursin("s shell", blegend)
        @test occursin(pr.ref, unstyled(frame(v, 165, 24)))

        # Each lens keeps its own cursor, so `tab` returns to where you were.
        v.sel = 2
        W.handle!(v, Int('G'), ctrl)
        @test v.bsel == length(v.brows) && v.sel == 2
        W.handle!(v, 9, ctrl)
        @test v.mode === :worktrees && v.sel == 2
        W.handle!(v, (W.K_SHIFT | 9), ctrl)                 # and back the other way
        @test v.mode === :branches && v.bsel == length(v.brows)

        # A branch is not a place: enter goes to the worktree that has it out.
        v.bsel = findfirst(b -> b.name == pr.branch, v.brows)
        W.handle!(v, 13, ctrl)
        @test v.mode === :worktrees && v.rows[v.sel].name == "side"
        # And offers to make one where there is none, which is the only thing
        # this list could see and not act on. The suggestion is beside the main
        # checkout, already typed and with the cursor after it.
        W.handle!(v, (W.K_SHIFT | 9), ctrl)
        v.bsel = findfirst(b -> b.name == "homeless", v.brows)
        @test W.handle!(v, 13, ctrl) === :ok
        @test v.mode === :branches
        pv = last(ctrl.stack)
        @test pv isa W.PromptView
        @test W.text(pv) == joinpath(root, "main-homeless")
        @test pv.buf.col == length(W.text(pv)) + 1     # and the cursor after it
        # Nothing runs on a branch either.
        W.handle!(v, Int('K'), ctrl)
        @test occursin("nothing runs on a branch", v.status)

        # A path git refuses asks again rather than losing what was typed, with
        # git's own complaint where the note was.
        pv.onsubmit(main)
        pv2 = last(ctrl.stack)
        @test pv2 isa W.PromptView && pv2 !== pv
        @test W.text(pv2) == main && occursin("exists", lowercase(pv2.note))
        @test v.mode === :branches
        empty!(ctrl.stack)
        # And one it accepts lands on the row it just made.
        made = joinpath(root, "made")
        pv.onsubmit(made)
        @test isempty(ctrl.stack)
        @test v.mode === :worktrees
        @test v.rows[v.sel].name == "made" && v.rows[v.sel].branch == "homeless"
        @test occursin("made", v.status)
        @test ispath(joinpath(made, ".git"))
        @test !isempty(first(b for b in v.brows if b.name == "homeless").worktree)
        # Nowhere left to suggest: a second one is refused by git, not by us.
        W.handle!(v, (W.K_SHIFT | 9), ctrl)
        v.bsel = findfirst(b -> b.name == "homeless", v.brows)
        W.handle!(v, 13, ctrl)
        @test v.mode === :worktrees && v.rows[v.sel].name == "made"

        # `h` works from either lens.
        st = W.BState(items, "worklog")
        v2 = W.worktree_view(items; onitem = x -> W.select_item!(st, x))
        W.handle!(v2, (W.K_SHIFT | 9), ctrl)
        v2.bsel = findfirst(b -> b.name == pr.branch, v2.brows)
        @test W.handle!(v2, Int('h'), ctrl) === :pop
        @test st.items[st.sel].url == pr.url
        v2.bsel = findfirst(b -> b.name == "homeless", v2.brows)
        @test W.handle!(v2, Int('h'), ctrl) === :ok
        @test occursin("no pull request", v2.status)

        # A click lands on the row under it - the border and the column
        # header are the two rows above the first - and the wheel moves the
        # cursor; a double click is `↵`, which from the branches lens is
        # the branch's worktree.
        v2.bsel = 1
        bi = findfirst(b -> b.name == "homeless", v2.brows)
        @test W.onmouse!(v2, W.MouseEvent(:press, 0, 10, 2 + bi, 0), ctrl, 100.0) === :ok
        @test v2.bsel == bi
        @test W.onmouse!(v2, W.MouseEvent(:press, 0, 10, 2 + bi, 0), ctrl, 100.2) === :ok
        @test v2.mode === :worktrees && v2.rows[v2.sel].name == "made"
        @test W.onmouse!(v2, W.MouseEvent(:wheeldown, 0, 10, 5, 0), ctrl, 200.0) === :ok
        @test v2.sel == min(length(v2.rows) + 1, findfirst(r -> r.name == "made", v2.rows) + 3)
        @test W.onmouse!(v2, W.MouseEvent(:press, 0, 10, 1, 0), ctrl, 300.0) === :ok  # the border

        # Newest tip first, across every repo at once.
        ats = [b.at for b in v.brows]
        @test issorted(ats; rev = true)

        # An empty list still renders and says which one is empty.
        e = W.WorktreeView(items, W.WorktreeRow[], W.BranchRow[], :branches,
                           1, 1, 1, 1, 1, 1, "", nothing, nothing, nothing, nothing, nothing,
                           (0.0, 0, 0), W.Session[], W.WtPlaces())
        ls = split(frame(e, 80, 24), "\n")
        @test length(ls) == 24 && all(width(l) == 80 for l in ls)
        @test occursin("no branches", join(ls, "\n"))
        e.mode = :active
        @test occursin("nothing running", frame(e, 80, 24))

        # The row at the bottom makes one: a repo and a branch in one line,
        # then the place, the same as for a branch that has none.
        v.mode = :worktrees
        W.handle!(v, Int('G'), ctrl)
        @test W.onnew(v) && W.currow(v) === nothing
        @test occursin("+ new worktree", unstyled(frame(v, 120, 40)))
        @test W.handle!(v, 13, ctrl) === :ok
        pv = last(ctrl.stack)
        @test pv isa W.PromptView && W.text(pv) == string(pr.repo, " ")
        pv.onsubmit("fresh")                             # no repo
        @test last(ctrl.stack) !== pv && occursin("one word", last(ctrl.stack).note) &&
              occursin("Type a repository and a branch", last(ctrl.stack).note)
        pv.onsubmit(string("no/where fresh"))
        @test occursin("no/where has no checkout registered", last(ctrl.stack).note)
        # The first time, the example is in the repo it is seeded with, and the
        # registered ones are named.
        @test occursin(string("`", pr.repo, " jn/fix`"), pv.note)
        @test occursin(string("Registered: ", pr.repo), pv.note)
        # A branch that is not here is made, from the default branch.
        pv.onsubmit(string(pr.repo, " fresh"))
        pp = last(ctrl.stack)
        @test W.text(pp) == joinpath(root, "main-fresh")
        @test occursin("a new branch, started from master.", pp.note) &&
              occursin("to use this path", pp.note)
        empty!(ctrl.stack)
        pp.onsubmit(joinpath(root, "fresh"))
        @test isempty(ctrl.stack) && v.mode === :worktrees
        @test v.rows[v.sel].name == "fresh" && v.rows[v.sel].branch == "fresh"
        @test W.git(main, "rev-parse", "fresh") == W.git(main, "rev-parse", "master")
        # And from a third word, when there is one.
        W.git(main, "commit", "--quiet", "--allow-empty", "-m", "second")
        W.handle!(v, Int('G'), ctrl); W.handle!(v, 13, ctrl)
        last(ctrl.stack).onsubmit(string(pr.repo, " older master~1"))
        pp = last(ctrl.stack)
        @test occursin("started from master~1", pp.note)
        empty!(ctrl.stack)
        pp.onsubmit(joinpath(root, "older"))
        @test v.rows[v.sel].branch == "older"
        @test W.git(main, "rev-parse", "older") == W.git(main, "rev-parse", "master~1")
    finally
        W.LOCAL[] = REPOS_SANDBOX
    end

    # With nothing registered the view still renders, and says so.
    W.LOCAL[] = joinpath(mktempdir(), "none.toml")
    try
        v = W.worktree_view(items)
        @test isempty(v.rows)
        ls = split(frame(v, 80, 24), "\n")
        @test length(ls) == 24 && all(width(l) == 80 for l in ls)
        @test occursin("no worktrees", join(ls, "\n"))
    finally
        W.LOCAL[] = REPOS_SANDBOX
    end
end

@testset "a worktree's sessions say what their panes are titled" begin
    items = W.loaditems()
    ctrl = W.Controller(); ctrl.running = true
    ses(k, title; dead = false) = W.SessionRow(string("wl-", k), k, false, false, dead, title)
    row(name, ss...) = W.WorktreeRow("o/r", "/x/" * name, name, name, false, false,
                                     0, 0, "", false, false, nothing, collect(ss))
    rows = [row("quiet", ses(:shell, "")),
            row("busy", ses(:agent, "\u2733 Count to forty"), ses(:shell, "me@box: ~/x")),
            row("cleared", ses(:agent, W.CLEARED_TITLE)),
            row("last")]
    # One whose child has exited has a line of its own, title or none, and
    # its letter on the badge of one waiting on you, until it is closed.
    gone = row("gone", ses(:agent, "\u2733 Count to forty"; dead = true), ses(:shell, ""; dead = true))
    @test unstyled.(W.session_lines(gone, 80)) ==
          ["       t  exited", "       T  exited \u00b7 \u2733 Count to forty"]
    @test faceon(W.THEME.rang_mark, ansi(W.session_marks(gone)))
    @test !faceon(W.THEME.rang_mark, ansi(W.session_marks(rows[2])))
    v = W.WorktreeView(items, rows, W.BranchRow[], :worktrees, 1, 1, 1, 1, 1, 1, "",
                       nothing, nothing, nothing, nothing, nothing, (0.0, 0, 0), W.Session[], W.WtPlaces())
    # A line under the row per titled session, in the letters' order; none for
    # a pane that never set one. The row that makes a worktree is one line.
    @test W.row_heights(v) == [1, 3, 2, 1, 1]
    out = unstyled(frame(v, 120, 30))
    @test occursin("T  \u2733 Count to forty", out) && occursin("t  me@box: ~/x", out)
    @test findfirst("t  me@box", out) < findfirst("T  \u2733 Count", out)
    @test occursin(string(W.CLEARED_TITLE, "  /cleared"), out)
    # The whole of the cursor's row is on screen: in a box of three lines, the
    # three-line row is the window.
    @test W.listwindow([1, 3, 2, 1, 1], 2, 1, 3) == (2, 2, 2:2)
    @test W.listwindow([1, 3, 2, 1, 1], 3, 1, 3) == (3, 3, 3:4)
    @test W.listwindow([1, 1, 1], 1, 1, 10) == (1, 1, 1:3)
    # The selection lights all of the row's lines.
    v.sel = 2
    lit = [l for l in split(frame(v, 120, 30), "\n") if faceon(W.THEME.select_bg, l)]
    @test length(lit) == 3
    # And a click on a title is a click on its worktree: the border, the
    # header, row one, then row two's three lines.
    click(y) = W.onmouse!(v, W.MouseEvent(:press, 1, 10, y, 0), ctrl, 100.0 + y)
    v.sel = 1; click(6); @test v.sel == 2
    v.sel = 1; click(7); @test v.sel == 3
    v.sel = 1; click(2); @test v.sel == 1
end
