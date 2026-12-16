# `render` is pure, so the whole screen is checked by construction: every row
# exactly `w` wide, every click landing where it looks, every copy unwrapped.

@testset "frame geometry" begin
    # Over the real snapshot, because what is being checked is the geometry: a
    # hand-built item list would not exercise the widths that actual titles do.
    for (w, h) in ((80, 24), (110, 40), (160, 50), (100, 12), (200, 60), (72, 8))
        st = mkstate()
        f = frame(st, w, h)
        ls = split(f, "\n")
        @test length(ls) == h
        @test all(width(l) == w for l in ls)
    end
end

@testset "a hyperlink is not somewhere to write another one" begin
    # Every comment header is an OSC 8 hyperlink to its own permalink, and a url
    # written in one comment is very often the permalink of another - nanosoldier
    # replies with a link to the `runbenchmarks()` comment that asked for the
    # run. `linkify` used to `replace` over the whole finished frame, so it put a
    # second `\e]8;;` inside the first, which terminates the outer sequence early
    # and prints the rest of the url as literal characters nothing has measured:
    # a row 224 columns wide in a 150-column terminal.
    ENV["COLUMNS"], ENV["LINES"] = "150", "40"
    st = mkstate()
    u = "https://github.com/JuliaLang/julia/pull/62396#issuecomment-5073694899"
    asked = W.Node("vtjnash  2026-07-24T19:39   @nanosoldier `runbenchmarks()`",
                   "", :md, false)
    asked.meta["url"] = u                       # its own permalink, as a header link
    answered = W.Node("nanosoldier  2026-07-25T03:37   The benchmark job",
                      string("The benchmark job [you requested](", u, ") is done."),
                      :md, false)
    answered.urls = [u]                         # ...and the same url in the body
    st.nodes = [asked, answered]
    for open in (false, true)
        answered.open = open
        f = frame(st, 150, 40)
        for l in split(f, "\n")
            @test width(l) == 150
        end
        @test !occursin("\e]8;;\e]8;;", f)      # never one inside another
    end
    # And the substitution it was there to make still happens: a url in the body
    # is still a link, it is only the sequences around it that are left alone.
    @test count(string("\e]8;;", u, "\e\\"), frame(st, 150, 40)) >= 2

    # The same tearing from the other direction. The link list is one entry per
    # url per *node*, so a url cited in four comments - nanosoldier posts one
    # report link per run - arrives here four times, and a loop of `replace`s
    # reads its own output: a url short enough to be shown whole is its own
    # display form, so the second pass found it inside the payload the first had
    # just written and hyperlinked that.
    short = W.shortlink(u, 60)
    line = string("see ", short, " twice")
    @test W.linkify(line, [short => u]) == W.linkify(line, [short => u, short => u])
    @test width(W.linkify(line, [short => u, short => u])) == width(line)
    # Longest first, so a display form that is the head of another cannot take
    # the match from it and send the reader somewhere else.
    a, b = "https://x.invalid/a", "https://x.invalid/ab"
    out = ansi(W.linkify("see https://x.invalid/ab here", [a => a, b => b]))
    @test occursin(string("\e]8;;", b, "\e\\"), out)
    @test !occursin(string("\e]8;;", a, "\e\\"), out)

    # Nothing is written inside a hyperlink that is already there, and that
    # includes the text between its ends: a footnote row links itself, and its
    # label is the very string these patterns match.
    made = W.osc8("https://x.invalid/a", "https://x.invalid/a")
    out = W.linkify("[1] " * made, ["https://x.invalid/a" => "https://x.invalid/a"])
    @test out == "[1] " * made                        # left exactly as it was
    @test !occursin("\e]8;;\e]8;;", ansi(out))

    # Two urls where one is the head of the other - an issue and a comment on
    # that issue is the everyday case - and both too long to be shown whole.
    # The rows link themselves where they are built, so each points at its own
    # url however alike the two are drawn; and elided in the middle, they are
    # not drawn alike either.
    iss = "https://github.com/JuliaLang/PackageCompiler.jl/issues/1234#issue-comment-anchor"
    cmt = string(iss, "#issuecomment-1701494121")
    @test W.shortlink(iss, 60) != W.shortlink(cmt, 60)
    @test endswith(W.shortlink(cmt, 60), "1701494121")   # the half that differs
    @test width(W.shortlink(cmt, 60)) <= 60
    two = mkstate()
    two.nodes = W.body_nodes("alice  2026-08-01   two links",
                             string("see [the issue](", iss, ") and [the comment](", cmt, ")"),
                             "http://x", true)
    two.loaded = string(two.items[two.sel].url, ":", two.mode)
    f = frame(two, 150, 40)
    got = [m[1] for m in eachmatch(r"\e\]8;;([^\e]+)\e", f)]
    @test iss in got && cmt in got
    @test !occursin("\e]8;;\e]8;;", f)
    for l in split(f, "\n"); @test width(l) == 150; end
end

@testset "a reference is a link, the way GitHub draws it" begin
    repo = "JuliaLang/julia"
    iss(n, r = repo) = string("https://github.com/", r, "/issues/", n)
    com(s, r = repo) = string("https://github.com/", r, "/commit/", s)
    targets(s) = [m[1] for m in eachmatch(r"\e\]8;;([^\e]+)\e", ansi(s))]
    al(s) = W.autolink(s, repo)

    @test targets(al("fixed by #52011, see also #7")) == [iss(52011), iss(7)]
    @test targets(al("in JuliaLang/Pkg.jl#4001 too")) == [iss(4001, "JuliaLang/Pkg.jl")]
    @test targets(al("reverted in 3f2a9c1 and a3f2a9c1d")) == [com("3f2a9c1"), com("a3f2a9c1d")]
    @test targets(al("JuliaLang/Pkg.jl@0ab12cd")) == [com("0ab12cd", "JuliaLang/Pkg.jl")]
    # What looks like one and is not: a number, a word, a colour, an entity, a
    # run too short, a tag with more after it, a path, and a url - whose
    # sha is `linkify`'s to link along with the rest of it.
    for s in ("1234567 defaced deadbeef", "#ffaa00ff &#123; abc12", "#12abc",
              "src/0ab12cd4.jl", "x-0ab12cd4",
              "https://github.com/JuliaLang/julia/commit/0ab12cd4 and https://x.invalid/#12")
        @test targets(al(s)) == []
    end
    # The text is the same text, and the columns the same columns.
    row = W.faced("0ab12cd4  2026-09-01T10:00  fix #12", W.THEME.dim)
    @test unstyled(al(row)) == unstyled(row)
    @test width(al(row)) == width(row)
    @test targets(al(row)) == [com("0ab12cd4"), iss(12)]
    # Nothing inside a link already there, and nothing at all without a
    # repository to point into.
    made = W.osc8("https://x.invalid/a", "see #12")
    @test al(made) == made
    @test W.autolink("fix #12", "") == "fix #12"

    # On a node: the thread's prose and its lists of commits, never a diff,
    # and only once the node knows its repository.
    md = W.Node("h", "fixed by #52011", :md, true)
    @test targets(join(W.nodelines(md, 80))) == []
    md = W.Node("h", "fixed by #52011", :md, true); md.meta["repo"] = repo
    @test targets(join(W.nodelines(md, 80))) == [iss(52011)]
    df = W.Node("h", "+x = 0ab12cd4 # 12", :diff, true); df.meta["repo"] = repo
    @test targets(join(W.nodelines(df, 80))) == []

    # `o` on a row of a push is that commit; on its header, or anywhere else
    # in the thread, it is not one.
    oids = ["0ab12cd4" * "0"^32, "1bc23de5" * "0"^32]
    run_ = [Dict("oid" => o, "at" => "2026-09-01T10:00:00Z", "by" => "alice",
                 "headline" => "commit $i") for (i, o) in enumerate(oids)]
    pn = W.push_node(run_, "https://github.com/JuliaLang/julia/pull/1")
    pn.meta["repo"] = repo
    @test pn.meta["oids"] == reverse(oids)              # drawn newest first
    @test targets(join(W.nodelines(pn, 80))) == [com("1bc23de5"), com("0ab12cd4")]
    st = mkstate()
    st.nodes = [W.Node("alice", "said #3", :md, true), pn]
    rs = W.rows(st.nodes, 80)
    at(pred) = findfirst(pred, rs)
    st.nrow = at(r -> r.node == 2 && r.header)
    @test W.commit_target(st, 80) === nothing
    st.nrow = at(r -> r.node == 2 && !r.header)
    @test W.commit_target(st, 80) == oids[2]
    st.nrow += 1
    @test W.commit_target(st, 80) == oids[1]
    st.nrow = at(r -> r.node == 1 && !r.header)
    @test W.commit_target(st, 80) === nothing
    # A pair of a range-diff is one commit, from anywhere on it; and under `d`
    # the rows of a hunk are a diff and `o` is the line - the one node there
    # that is a commit is the message over a one-commit diff (`since.jl`).
    rd = W.rangediff_nodes("1:  aaaaaaa ! 1:  bbbbbbb subj\n    @@ x\n")
    st.mode = :pushed; st.nodes = rd; st.nrow = 1
    @test W.commit_target(st, 80) == "bbbbbbb"
    st.mode = :diff
    st.nodes = W.hunk_nodes("diff --git a/f b/f\n@@ -1 +1 @@\n-x\n+y\n", "u"); st.nrow = 2
    @test W.commit_target(st, 80) === nothing
end

@testset "a click on a url copies it" begin
    # Owning the mouse is what makes this possible: a link can be acted on here
    # rather than handed to a terminal that may or may not know what an OSC 8
    # hyperlink is. `y` and this are the same copy.
    st = mkstate()
    u = "https://github.com/JuliaLang/julia/issues/18004#issuecomment-372112478"
    # A footnote row shows an elided url and carries the whole one in its
    # source, so anywhere on it is that link.
    fn = W.Row(1, false, string("[1] ", W.shortlink(u, 30)), string("[1] ", u), 0)
    @test W.link_at(st, fn, 1) == u
    @test W.link_at(st, fn, 20) == u
    # A url in prose is where it prints, and a click has to land inside it -
    # the rest of the row is text somebody may want to select instead.
    line = "see https://example.com/a here"
    r = W.Row(1, false, line, line, 0)
    @test W.link_at(st, r, 6) == "https://example.com/a"
    @test W.link_at(st, r, 4) == ""                 # the space before it
    @test W.link_at(st, r, 27) == ""                # "here"
    # Wrapping cuts a long url in half, and half a url is useless pasted - so
    # the answer comes off the written line rather than off the row.
    cut = "the fix is in https://github.com/JuliaLang/"
    r2 = W.Row(1, false, cut, string(cut, "julia/pull/17113 which landed"), 0)
    @test W.link_at(st, r2, 20) == "https://github.com/JuliaLang/julia/pull/17113"
    # Prose that merely contains a slash is not a link.
    r3 = W.Row(1, false, "and/or something", "and/or something", 0)
    @test isempty(W.link_at(st, r3, 4))

    # End to end, through the geometry a real click goes through.
    ENV["COLUMNS"], ENV["LINES"] = "160", "50"
    st2 = mkstate()
    st2.nodes = [W.Node("someone  2026-09-02", "see https://example.com/x here", :md, true)]
    st2.loaded = string(st2.items[st2.sel].url, ":", st2.mode)
    frame(st2, 160, 50)
    L = W.layout(st2, 160, 50)
    ctrl = W.Controller()
    rs = W.rows(st2.nodes, L.riw)
    i = findfirst(x -> occursin("https://example.com/x", unstyled(x.text)), rs)
    @test i !== nothing
    c = first(findfirst("https://", unstyled(rs[i].text))) + 4
    W.onmouse!(st2, W.MouseEvent(:press, 0, L.rx + c, L.ry + 1 + st2.hdr + i - 1, 0), ctrl)
    @test occursin("copied", st2.status) && occursin("example.com/x", st2.status)
    # Copying is not the start of a selection: a drag from here selects nothing.
    @test st2.anchor == 0
    # And a click on the prose beside it still starts one, as it always did.
    st2.status = ""
    W.onmouse!(st2, W.MouseEvent(:press, 0, L.rx + 2, L.ry + 1 + st2.hdr + i - 1, 0), ctrl)
    @test isempty(st2.status) && st2.anchor == i
end

@testset "a drag held past the thread's edge goes on selecting" begin
    ENV["COLUMNS"], ENV["LINES"] = "160", "50"
    st = mkstate()
    st.nodes = [W.Node("someone  2026-09-02",
                       join((string("line ", i) for i in 1:200), "\n\n"), :md, true)]
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    frame(st, 160, 50)
    L = W.layout(st, 160, 50)
    ctrl = W.Controller()
    st.wake = ctrl                  # what arms the timer; not running, so no event
    n = length(W.rows(st.nodes, L.riw))
    inner = L.rh - 2
    was = W.TermIFrame.DRAG_SCROLL[]
    W.TermIFrame.DRAG_SCROLL[] = 0.01
    ev(kind, y; x = L.rx + 4) = W.onmouse!(st, W.MouseEvent(kind, 0, x, y, 0), ctrl)
    # A press on a row of the thread, and a drag to the row below it.
    ev(:press, L.ry + st.hdr + 4)
    a = st.anchor
    @test a > 0 && st.dragging
    ev(:drag, L.ry + st.hdr + 5)
    @test (st.sela, st.selb) == (a, a + 1)
    # Past the bottom: one row past the last drawn, at once.
    top = st.ntop
    ev(:drag, L.ry + L.rh + 2)
    @test st.nrow == top - st.hdr + inner && st.selb == st.nrow
    @test st.edge == 1 && st.ticker !== nothing
    # Moving across out there selects no further; the timer does.
    ev(:drag, L.ry + L.rh + 2; x = L.rx + 20)
    first_ = st.nrow
    @test st.nrow == first_
    @test !W.drag_step!(st)           # not yet due: another wake takes no step
    for k in 1:2
        wait(st.ticker)               # the wake the controller would be sent
        @test W.drag_step!(st)
        @test st.nrow == first_ + k && st.selb == st.nrow && st.sela == a
    end
    # The window follows the cursor, so the next frame has scrolled.
    frame(st, 160, 50)
    @test st.ntop > top
    # Back over the pane, the timer stops, and the drag selects as before.
    ev(:drag, L.ry + st.hdr + 5)
    @test st.edge == 0 && st.ticker === nothing
    # Up comes the button, past the edge or not: the selection is said.
    ev(:drag, L.ry + L.rh + 2)
    ev(:release, L.ry + L.rh + 2)
    @test !st.dragging && st.ticker === nothing
    @test occursin("rows selected", st.status)
    # Past the top, upward, and never past the first row.
    st.nrow, st.ntop = 3, 1
    frame(st, 160, 50)
    ev(:press, L.ry + st.hdr + 2)
    ev(:drag, L.ry - 1)
    @test st.nrow == 1
    wait(st.ticker)
    @test !W.drag_step!(st) && st.nrow == 1 && st.ticker === nothing
    ev(:release, L.ry - 1)
    # A drag that did not start in the thread is not the thread's.
    st.status = ""
    ev(:drag, L.ry + L.rh + 2)
    @test !st.dragging && st.ticker === nothing && isempty(st.status)
    W.TermIFrame.DRAG_SCROLL[] = was
    @test n > inner                    # there was somewhere to scroll to
end

@testset "a double click copies, and a mark says what will be" begin
    # OSC 8 hands a link to the terminal and hopes; owning the mouse means the
    # copy can be made here, where the whole url is known. The same applies to
    # everything else on the row: a double click is the gesture everybody
    # already makes at a word they want.
    ENV["COLUMNS"], ENV["LINES"] = "150", "40"
    st = mkstate()
    st.nodes = W.body_nodes("alice  2026-08-01   a remark",
                            "It is in `typeinfer.jl:544`, at the widening.",
                            "https://x.invalid/c", true)
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    frame(st, 150, 40)
    L = W.layout(st, 150, 40)
    ctrl = W.Controller()
    rs = W.rows(st.nodes, L.riw, true)
    body = findfirst(r -> occursin("typeinfer", r.src) && !r.header, rs)
    txt = unstyled(rs[body].text)
    at_word = first(findfirst("typeinfer", txt)) + 3
    r = rs[body]
    # The word is the run of non-space around the pointer, so a path or an
    # identifier with a dot in it comes back whole. Its backticks and the comma
    # after it do not: they are what somebody wrote around the thing.
    @test W.word_at(st, r, at_word) == "typeinfer.jl:544"
    @test W.word_at(st, r, first(findfirst("at the", txt))) == "at"
    @test isempty(W.word_at(st, r, findfirst(isspace, txt)))
    # A url is a word too, and the whole of one even where the wrapping cut it.
    fn = W.Row(1, false, "[1] https://x.invalid/c", "[1] https://x.invalid/c", 0)
    @test W.word_at(st, fn, 3) == "https://x.invalid/c"

    y0 = L.ry + 1 + st.hdr
    click(x, y, at) = W.onmouse!(st, W.MouseEvent(:press, 0, x, y, 0), ctrl, at)
    st.status = ""
    click(L.rx + at_word, y0 + body - 1, 100.0)
    @test isempty(st.status)                       # one click is not a copy
    click(L.rx + at_word, y0 + body - 1, 100.2)
    @test st.status == "copied typeinfer.jl:544"
    # Two presses too far apart are two presses.
    st.status = ""
    click(L.rx + at_word, y0 + body - 1, 200.0)
    click(L.rx + at_word, y0 + body - 1, 200.0 + W.DOUBLECLICK[] + 0.1)
    @test isempty(st.status)

    # The mark is drawn at the end of a header, and only where the pane is
    # actually drawn - it is an offer to click, and `m` can hand the mouse back
    # to the terminal.
    @test endswith(unstyled(rs[1].text), W.COPYMARK)
    @test !occursin(W.COPYMARK, unstyled(W.rows(st.nodes, L.riw)[1].text))
    @test all(width(r.text) <= L.riw for r in rs)
    st.status = ""
    click(L.rx + L.riw, y0, 300.0)                 # the mark, at the right edge
    @test st.status == string("copied ", count(==('\n'), W.node_text(st.nodes, 1, L.riw)) + 1,
                              " lines")
    @test W.node_text(st.nodes, 1, L.riw) == "It is in `typeinfer.jl:544`, at the widening."
    # ...and the fold marker at the other end still folds rather than copies.
    # `hitpane` puts inner column 1 at `px + 2`, so both ends are two columns
    # wide here: the marker, and the mark with the space in front of it.
    click(L.rx + 2, y0, 400.0)
    @test !st.nodes[1].open

    # What the mark copies is what folding that header would hide: the node and
    # everything nested under it, bodies only, as written - the block lifted
    # out of the prose fenced again. A hunk is the exception - what is nested
    # under one is a conversation about the code, not part of it.
    split_ = W.body_nodes("bob  2026-08-02   prose then code",
                          "before\n\n```julia\nx = 1\n```\n\nafter", "http://x", true)
    @test W.node_text(split_, 1, 80) == "before\n\n```julia\nx = 1\n```\n\nafter"
    @test W.node_text(split_, 2, 80) == "x = 1"

    # A fenced block is a node with a header of its own, so it has a mark of its
    # own - which is the case this is most wanted for: the code without the
    # sentence around it. It copies the same folded, since `node_text` reads the
    # node rather than the screen.
    st.nodes = W.body_nodes("bob  2026-08-02   try this",
                            "Try:\n\n```julia\nusing Downloads\nx = 1\n```\n\nand report back.",
                            "http://x", true)
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    frame(st, 150, 40)
    for folded in (false, true)
        st.nodes[2].open = !folded
        rs2 = W.rows(st.nodes, L.riw, true)
        code = findfirst(r -> r.header && r.node == 2, rs2)
        @test endswith(unstyled(rs2[code].text), W.COPYMARK)    # nested, at the edge
        st.status = ""
        click(L.rx + L.riw, y0 + code - 1, folded ? 600.0 : 700.0)
        @test st.status == "copied 2 lines"
        @test W.node_text(st.nodes, 2, L.riw) == "using Downloads\nx = 1"
    end
    hunk = W.Node("a.jl  @@ 1,2 @@", "-old\n+new", :diff, true)
    merge!(hunk.meta, Dict{String,Any}("file" => "a.jl", "start" => 1, "count" => 2,
                                       "ostart" => 1, "ocount" => 2,
                                       "body" => "-old\n+new", "up" => 0, "down" => 0))
    talk = W.Node("alice  2026-08-01T10:00", "a remark", :md, true, 1)
    @test W.node_text([hunk, talk], 1, 80) == "-old\n+new"

    # In the item list there is one thing worth copying, and a double click on
    # the row you are already on is how it is asked for.
    st2 = mkstate()
    frame(st2, 150, 40)
    st2.focus = :list
    row = L.ly + 1 + 1 + st2.sel        # the import row leads, so +1
    st2.status = ""
    W.onmouse!(st2, W.MouseEvent(:press, 0, L.lx + 4, row, 0), ctrl, 500.0)
    was = st2.sel
    W.onmouse!(st2, W.MouseEvent(:press, 0, L.lx + 4, row, 0), ctrl, 500.2)
    @test st2.sel == was
    @test occursin("copied", st2.status) && occursin(st2.items[was].ref, st2.status)
end

@testset "click maps to the row under it" begin
    ENV["COLUMNS"], ENV["LINES"] = "160", "50"
    st = mkstate()
    frame(st, 160, 50)
    L = W.layout(st, 160, 50)
    ctrl = W.Controller()

    # A click on the list pane's content rows selects what the frame drew
    # there: the import row is drawn in front of item 1, and under the clock
    # the list opens in a rule is drawn above it too, so the drawn rows run
    # ahead of the item indices by more than one (`listmap`).
    press(x, y) = W.onmouse!(st, W.MouseEvent(:press, 0, x, y, 0), ctrl)
    @test st.listmap[1] == 0 && st.listmap[2] == -1 && st.listmap[3] == 1
    press(L.lx + 3, L.ly + 4)
    @test st.focus === :list && st.sel == 2
    # And the first row is that import row, which is selection zero.
    press(L.lx + 3, L.ly + 1)
    @test st.focus === :list && st.sel == 0
    press(L.lx + 3, L.ly + 2)                      # the rule: the row under it
    @test st.sel == 1
    press(L.lx + 3, L.ly + 3)
    @test st.sel == 1

    # Clicking the detail pane's first content row lands on the first title row,
    # which is header, not content - so nrow stays put and focus moves.
    st2 = mkstate()
    frame(st2, 160, 50)
    L = W.layout(st2, 160, 50)
    press2(x, y) = W.onmouse!(st2, W.MouseEvent(:press, 0, x, y, 0), ctrl)
    press2(L.rx + 10, L.ry + 1 + st2.hdr)          # first node row (its header)
    @test st2.focus === :detail && st2.nrow == 1

    # Column 1-2 of a header row is the fold marker.
    @test st2.nodes[1].open
    press2(L.rx + 2, L.ry + 1 + st2.hdr)
    @test !st2.nodes[1].open
    press2(L.rx + 2, L.ry + 1 + st2.hdr)
    @test st2.nodes[1].open

    # A nested node's marker is after its indent, and the indent is nobody's.
    st3 = mkstate()
    st3.nodes = [W.Node("someone  2026-09-02", "text", :md, true),
                 W.Node("code", "x = 1", :plain, true, 1)]
    st3.loaded = string(st3.items[st3.sel].url, ":", st3.mode)
    frame(st3, 160, 50)
    j = findfirst(r -> r.node == 2 && r.header, W.rows(st3.nodes, L.riw))
    press3(x) = W.onmouse!(st3, W.MouseEvent(:press, 0, x, L.ry + st3.hdr + j, 0), ctrl)
    press3(L.rx + 2)
    @test st3.nodes[2].open && st3.nodes[1].open
    press3(L.rx + 4)
    @test !st3.nodes[2].open

    # Clicking past the end of the content, or on a border, changes nothing.
    frame(st2, 160, 50)
    before = (st2.nrow, st2.sel, st2.focus)
    press2(L.rx + 10, L.ry + L.rh - 3)      # blank rows below the last node
    @test (st2.nrow, st2.sel, st2.focus) == before
    press2(L.rx, L.ry + 4)                  # the pane border
    @test (st2.nrow, st2.sel, st2.focus) == before
    press2(L.rx + 10, 1)                    # the title bar
    @test (st2.nrow, st2.sel, st2.focus) == before
    press2(L.rx + 10, 50)                   # the footer
    @test (st2.nrow, st2.sel, st2.focus) == before
end

@testset "drag selects, and the copy is unwrapped" begin
    ENV["COLUMNS"], ENV["LINES"] = "160", "50"
    st = mkstate()
    frame(st, 160, 50)
    L = W.layout(st, 160, 50)
    ctrl = W.Controller()
    y0 = L.ry + 1 + st.hdr
    W.onmouse!(st, W.MouseEvent(:press, 0, L.rx + 10, y0 + 1, 0), ctrl)
    W.onmouse!(st, W.MouseEvent(:drag, 0, L.rx + 10, y0 + 3, 0), ctrl)
    W.onmouse!(st, W.MouseEvent(:release, 0, L.rx + 10, y0 + 3, 0), ctrl)
    @test W.selrange(st) == (2, 4)

    txt = W.selection_text(st, L.riw)
    @test !isempty(txt)
    @test !occursin('\e', txt)                       # no escapes in the paste
    # The wrapped paragraph comes back as the one line it was written as.
    @test occursin("A paragraph long enough that it has to be wrapped across several rows", txt)
    @test length(split(txt, "\n")) < 4               # fewer lines out than rows in

    # A code block is drawn padded to the pane, and the padding is not part
    # of what a copy of it gives back.
    n = W.Node("h", "prose\n\n```\nshort line\nanother\n```\n", :md, true)
    W.nodelines(n, 60)
    @test [sr for (_, sr) in n.srcs if !isempty(sr)] == ["prose", "short line", "another"]

    # The selection survives a redraw and shows in the pane title.
    f = frame(st, 160, 50)
    @test occursin("3 selected", f)
    @test W.selrange(st) == (2, 4)

    # Moving the cursor drops it; y with nothing selected still copies a URL.
    W.handle!(st, Int('j'), ctrl)
    @test W.selrange(st) === nothing

    # The keyboard half of the same thing, which is what the mouse could do and
    # nothing else could: shift on the arrows, and `J`/`K` under the hand that
    # is already on `j`/`k`.
    st.focus = :detail
    st.nrow = 2
    W.handle!(st, Int('J'), ctrl)
    @test W.selrange(st) == (2, 3) && st.nrow == 3
    W.handle!(st, (W.K_SHIFT | W.K_DOWN), ctrl)
    @test W.selrange(st) == (2, 4) && st.nrow == 4
    # Back through the anchor and out the other side, the way a drag does.
    for _ in 1:4; W.handle!(st, Int('K'), ctrl); end
    @test W.selrange(st) == (1, 2) && st.nrow == 1
    @test occursin("rows selected", st.status)
    # An unshifted arrow still drops it, and so does one with any other
    # modifier held, which is the arrow.
    W.handle!(st, W.K_DOWN, ctrl)
    @test W.selrange(st) === nothing
    W.handle!(st, (W.K_SHIFT | W.K_DOWN), ctrl); was = st.nrow
    W.handle!(st, (W.K_CTRL | W.K_DOWN), ctrl)
    @test W.selrange(st) === nothing && st.nrow == was + 1
    # In the list there is no selection to extend, so they are the arrows.
    st.focus = :list
    was = st.sel
    W.handle!(st, (W.K_SHIFT | W.K_DOWN), ctrl)
    @test st.sel == was + 1 && W.selrange(st) === nothing
end

@testset "a long header wraps instead of being cut" begin
    long = "nalimilan  2018-03-16T21:13   Sorry, I do not really understand your example"
    n = W.Node(long, "body text", :md, true)
    nested = W.Node("a nested header long enough that it will not fit either", "b", :md, true, 1)

    for w in (30, 40, 60, 96)
        rs = W.rows([n, nested], w)
        @test all(width(r.text) <= w for r in rs)      # nothing overflows
        hdr = [r for r in rs if r.node == 1 && r.header]
        # Every word of the header survives somewhere.
        joined = replace(unstyled(join([r.text for r in hdr], " ")), r"[─]+" => "")
        @test all(occursin(word, joined) for word in split(long))
        @test !occursin("…", joined)                      # not truncated
        @test hdr[1].part == 0 && all(r.part == 1 for r in hdr[2:end])
        @test occursin("▾", unstyled(hdr[1].text))
        length(hdr) > 1 && @test !any(occursin("▾", unstyled(r.text)) for r in hdr[2:end])
    end
    @test length([r for r in W.rows([n, nested], 30) if r.node == 1 && r.header]) > 1
    @test length([r for r in W.rows([n, nested], 200) if r.node == 1 && r.header]) == 1

    # The things that assumed one row per header still find the first one.
    st = mkstate()
    st.nodes = [n, nested]
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    rs = W.rows(st.nodes, 40)
    @test W.headerrow(st, 1, 40) == 1
    st.nrow = 1
    W.jumpnode(st, 1, 40)
    @test rs[st.nrow].node == 2 && rs[st.nrow].part == 0   # skips continuations
end

@testset "folding takes what is nested under it" begin
    ns = [W.Node("comment", "body", :md, true), W.Node("folded", "hidden", :md, true, 1),
          W.Node("deeper", "also hidden", :md, true, 2), W.Node("sibling", "shown", :md, true)]
    # Eight rows of content and one blank, which is the gap above the second
    # top-level header: the rule it draws needs something to be a rule under.
    rs0 = W.rows(ns, 60)
    @test length(rs0) == 9
    @test count(r -> isempty(unstyled(r.text)), rs0) == 1
    # And it is a header continuation, so nothing that counts a node's body rows
    # counts the spacing it is drawn with.
    blank = first(r for r in rs0 if isempty(unstyled(r.text)))
    @test blank.header && blank.part == 1 && isempty(blank.src)
    # A top-level header carries a rule out to the pane edge; ignore it here.
    derule(x) = String(rstrip(replace(unstyled(x), r"[─ ]+$" => "")))
    ns[1].open = false
    shown = [derule(r.text) for r in W.rows(ns, 60)]
    @test shown == ["▸ comment", "", "▾ sibling", "shown"]
    ns[1].open = true; ns[2].open = false
    shown = [derule(r.text) for r in W.rows(ns, 60)]
    @test !any(occursin("deeper", x) for x in shown)     # the run below it goes too
    @test any(occursin("sibling", x) for x in shown)     # but not its uncle

    # The rule runs to the pane edge on a top-level header and not on a nested
    # one, which is what separates one comment from the next.
    ns[1].open = true; ns[2].open = true
    rs = W.rows(ns, 60)
    top = first(r for r in rs if occursin("comment", unstyled(r.text)))
    nested = first(r for r in rs if occursin("folded", unstyled(r.text)))
    @test width(top.text) == 60
    @test !occursin("─", unstyled(nested.text))
end

@testset "review comments land on their hunk" begin
    hunk(file, start, count, ostart = start, ocount = count) = begin
        n = W.Node("$file  @@ $start,$count @@", "-old\n+new", :diff, true)
        merge!(n.meta, Dict{String,Any}("file" => file, "start" => start, "count" => count,
                                        "ostart" => ostart, "ocount" => ocount,
                                        "body" => "-old\n+new", "up" => 0, "down" => 0))
        n
    end
    cmt(id, path, line; reply = nothing, side = "RIGHT", who = "alice") =
        Dict{String,Any}("id" => id, "path" => path, "line" => line, "side" => side,
                         "in_reply_to_id" => reply, "body" => "a remark",
                         "user" => Dict{String,Any}("login" => who),
                         "created_at" => "2026-08-01T10:00:00Z")

    hs = [hunk("a.jl", 10, 5), hunk("b.jl", 100, 3)]
    out = W.attach_comments(copy(hs), [cmt(1, "a.jl", 12), cmt(2, "a.jl", 12; reply = 1),
                                       cmt(3, "b.jl", 101)], "http://x")
    hdr(n) = unstyled(n.header)
    @test occursin("💬1", hdr(out[1]))                    # the hunk says so
    @test hdr(out[2]) == "alice  2026-08-01 10:00   a remark" && out[2].depth == 1
    # The peek is what makes a folded comment readable, and what makes an open
    # one say itself twice - so open, the header is the byline alone and the
    # words are on the row underneath it, once.
    open_ = unstyled(first(r.text for r in W.rows(out, 90) if r.node == 2))
    @test occursin("alice  2026-08-01 10:00", open_) && !occursin("a remark", open_)
    out[2].open = false
    @test occursin("a remark",
                   unstyled(first(r.text for r in W.rows(out, 90) if r.node == 2)))
    out[2].open = true
    # A range-diff pair's subject is not a peek: the body under it is the
    # commit's diff, which repeats no part of its title, so opening the node
    # keeps the title.
    rd = W.rangediff_nodes("1:  aaaaaaa ! 1:  bbbbbbb the subject\n    @@ x\n")
    @test rd[1].open && occursin("the subject", unstyled(W.rows(rd, 90)[1].text))
    @test out[3].depth == 2                               # the reply nests under it
    @test occursin("💬1", hdr(out[4]))                    # and the second hunk

    # Out of range, wrong file, and outdated all go to the same folded bucket.
    out = W.attach_comments(copy(hs), [cmt(1, "a.jl", 999), cmt(2, "z.jl", 3),
                                       cmt(3, "a.jl", nothing)], "http://x")
    bucket = findfirst(n -> occursin("since changed", hdr(n)), out)
    @test bucket !== nothing
    @test !out[bucket].open                               # folded, so they are away
    @test count(n -> n.depth == 1, out[bucket:end]) == 3
    @test !any(occursin("a remark", unstyled(r.text)) for r in W.rows(out, 90))

    # A comment on a deleted line is anchored to the old side of the hunk.
    hs2 = [hunk("a.jl", 10, 5, 40, 6)]
    out = W.attach_comments(copy(hs2), [cmt(1, "a.jl", 42; side = "LEFT")], "http://x")
    @test occursin("💬1", hdr(out[1])) && length(out) == 2

    # And the hunk says *where* it is being talked about, not only that it is:
    # the row each thread hangs off carries the same mark its header counts.
    # `-old` is the first line of this hunk's body and is old line 40; `+new` is
    # the second and is new line 10. The mark is the row's gutter - drawn over
    # the pane's left border, where the eye is, and not after the text, where
    # it was and was not seen - so the text is the diff line alone.
    marked = W.attach_comments(copy([hunk("a.jl", 10, 2, 40, 2)]),
                               [cmt(1, "a.jl", 40; side = "LEFT"),
                                cmt(2, "a.jl", 10), cmt(3, "a.jl", 10; reply = 2)],
                               "http://x")
    @test W.hunk_marks(marked[1]) == Dict(1 => (1, 0), 2 => (1, 0))
    body = [r for r in W.rows(marked, 70) if r.node == 1 && !r.header]
    @test [unstyled(r.text) for r in body] == ["-old", "+new"]
    @test [unstyled(r.gutter) for r in body] == ["💬", "💬"]
    @test all(isempty(r.gutter) for r in W.rows(marked, 70) if r.header)
    # Two threads on one line say their count at the end of the row, since the
    # gutter has room for the mark and not for a number.
    two = W.attach_comments(copy([hunk("a.jl", 10, 2, 40, 2)]),
                            [cmt(1, "a.jl", 10), cmt(2, "a.jl", 10)], "http://x")
    tworows = [r for r in W.rows(two, 70) if r.node == 1 && !r.header]
    @test unstyled(tworows[2].text) == "+new  💬2" && unstyled(tworows[2].gutter) == "💬"
    @test isempty(tworows[1].gutter)
    # On screen: the mark stands where the border was on that row, and the
    # border is there on the rows around it.
    st = mkstate(); st.mode = :diff; st.nodes = marked
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    pane = unstyled.(W.detail_pane(st, st.items[st.sel], 60, 12, true))
    at = findfirst(l -> occursin("-old", l), pane)
    @test at !== nothing && startswith(pane[at], "💬-old")
    @test startswith(pane[at + 1], "💬+new") && startswith(pane[at - 1], "│")
    # Two threads on the hunk, one on each of its two lines - and the reply is
    # not a third of either: the thread is what hangs off a line, which is what
    # the header has always counted. A lone thread's mark carries no number,
    # since `💬1` is `💬` said twice.
    @test occursin("💬2", hdr(marked[1]))
    # The mark is drawn on the row and is not part of the diff, so a copy of the
    # row is the line as it was written.
    @test [r.src for r in W.rows(marked, 70) if r.node == 1 && !r.header] ==
          ["-old", "+new"]
    # A settled thread is marked the way the header marks it.
    done_ = W.attach_comments(copy([hunk("a.jl", 10, 2, 40, 2)]),
                              [cmt(1, "a.jl", 10)], "http://x", Set([1]))
    @test W.hunk_marks(done_[1]) == Dict(2 => (0, 1))
    @test occursin("✓", [unstyled(r.text) for r in W.rows(done_, 70) if r.node == 1][3])
    # `[`/`]` widens the hunk upwards, which moves every row and no line number
    # - so the marks are kept as line numbers and worked out against the hunk as
    # it now stands. Two rows of context above turn row 2 into row 4.
    wide = marked[1]
    wide.raw = string(" ctx\n ctx\n", wide.meta["body"])
    wide.meta["up"] = 2; wide.cw = -1
    @test W.hunk_marks(wide) == Dict(3 => (1, 0), 4 => (1, 0))
    # And the tally survives that rebuild, which throws the header away.
    wide.header = string(wide.meta["file"], "  @@ 10,2 @@", get(wide.meta, "tally", ""))
    @test occursin("💬2", unstyled(wide.header))
end

@testset "a diff header says what it heads by its background" begin
    txt = "diff --git a/a.jl b/a.jl\nindex 1..2 100644\n--- a/a.jl\n+++ b/a.jl\n" *
          "@@ -1 +1 @@\n-a\n+b\n@@ -9 +9 @@\n-c\n+d\n" *
          "diff --git a/new.jl b/new.jl\nnew file mode 100644\n--- /dev/null\n" *
          "+++ b/new.jl\n@@ -0,0 +1 @@\n+x\n" *
          "diff --git a/c.jl b/c.jl\n--- a/c.jl\n+++ b/c.jl\n@@ -1 +1 @@\n-e\n+f\n"
    ns = W.hunk_nodes(txt, "http://x")
    # Said once, before the first hunk, and not carried to the file after.
    @test [n.meta["newfile"] for n in ns] == [false, false, true, false]
    c = W.Node("someone  2026-09-02", "a comment", :md, true, 1)
    c.meta["comment_id"] = 7
    insert!(ns, 2, c)
    st = mkstate()
    st.mode = :diff
    st.nodes = ns
    try
        W.load_theme!(joinpath(W.ROOT, "themes", "github-dark-256.toml"))
        rs = W.rows(ns, 80)
        bgof(i) = W.header_bg(st, rs[findfirst(r -> r.node == i && r.header &&
                                                    !isempty(r.text), rs)])
        @test bgof(1) == W.THEME.diff_hunk_bg != W.Face()
        @test bgof(2) == W.THEME.diff_comment_bg != W.Face()
        @test bgof(4) == W.THEME.diff_file_bg != W.Face()
        # Not a body row, and not the blank row above a header.
        @test all(W.header_bg(st, r) == W.Face() for r in rs
                  if !r.header || (r.part == 1 && isempty(r.text)))
        # And the cursor's outranks it, so the cursor still shows on a header.
        st.focus = :detail
        st.nrow = findfirst(r -> r.node == 1 && r.header, rs)
        st.loaded = string(st.items[st.sel].url, ":", st.mode)
        out = frame(st, 160, 50)
        @test faceon(W.THEME.diff_file_bg, out) && faceon(W.THEME.cursor_active_bg, out)
        # A comment in the history is not a diff's, and has none.
        st.mode = :comments
        @test bgof(2) == W.Face()
    finally
        W.load_theme!(THEME_DEFAULT)
    end
end

@testset "a thread's comment headers are its boxes" begin
    keepdir, keepfresh = W.CACHE_DIR[], W.CACHE_FRESH[]
    W.CACHE_DIR[] = joinpath(mktempdir(), "cache")
    W.CACHE_FRESH[] = 600.0
    it = W.Item(url = "https://github.com/o/r/pull/1", ref = "r#1", repo = "o/r",
                number = 1, title = "t", is_pr = true)
    c(who, t, body) = Dict("user" => Dict("login" => who), "created_at" => t,
                           "body" => body, "html_url" => it.url)
    try
        me = W.login()
        @test !isempty(me)
        W.cache_put(W.thread_key(it.url),
                    (body = Dict("user" => Dict("login" => "someone"), "body" => "the ask",
                                 "html_url" => it.url, "created_at" => "2026-09-01T00:00:00Z"),
                     comments = [c(me, "2026-09-02T00:00:00Z", "mine\n\n```\ncode\n```"),
                                 c("someone", "2026-09-04T00:00:00Z", "theirs")],
                     commits = [Dict("oid" => "a"^40, "at" => "2026-09-03T00:00:00Z",
                                     "by" => "someone", "headline" => "fix")],
                     events = [Dict("kind" => "closed", "at" => "2026-09-05T00:00:00Z",
                                    "by" => "someone")],
                     lines = Dict("additions" => 40, "deletions" => 2)))
        ns = W.comment_nodes(it, W.utcnow())
        # How big the whole change is came with the thread, for the border.
        @test W.diff_size(ns) == (40, 2)
        st = mkstate()
        st.mode = :comments
        st.nodes = ns
        W.load_theme!(joinpath(W.ROOT, "themes", "github-dark-256.toml"))
        rs = W.rows(ns, 80)
        bgof(pred) = (i = findfirst(pred, ns);
                      W.header_bg(st, rs[findfirst(r -> r.node == i && r.header &&
                                                        !isempty(r.text), rs)]))
        has(s) = n -> occursin(s, unstyled(n.header))
        @test bgof(has("opened this")) == W.THEME.thread_bg != W.Face()
        @test bgof(n -> n.depth == 0 && occursin("mine", n.raw)) == W.THEME.thread_mine_bg != W.Face()
        @test bgof(n -> n.depth == 0 && occursin("theirs", n.raw)) == W.THEME.thread_bg
        # The timeline between the boxes is not one, nor is a block inside one.
        @test bgof(has("pushed")) == W.Face()
        @test bgof(has("closed")) == W.Face()
        @test bgof(has("code")) == W.Face()
        # And it is the thread's: the same nodes under `d` are not.
        st.mode = :diff
        @test bgof(has("opened this")) == W.Face()
    finally
        W.load_theme!(THEME_DEFAULT)
        W.CACHE_DIR[], W.CACHE_FRESH[] = keepdir, keepfresh
    end
end

@testset "a control character in a diff is drawn, not obeyed" begin
    # An escape in a diff is a command to the terminal the frame is on, and gh
    # refuses to pipe one. Here it is asked for anyway, and what reaches the
    # rows is caret notation, with the count on the first row - the top, where
    # a long diff does not push it off the screen.
    txt = "diff --git a/a.jl b/a.jl\n--- a/a.jl\n+++ b/a.jl\n@@ -1,2 +1,2 @@\n" *
          " same\n-old \e[31mred\e[0m\n+new \x07bell\r\n"
    ns = W.hunk_nodes(txt, "http://x")
    @test length(ns) == 2
    @test occursin("1 carriage return (^M) · 3 control characters", unstyled(ns[1].header))
    @test ns[1].kind === :plain && !haskey(ns[1].meta, "file")   # stepped over
    @test ns[2].raw == " same\n-old ^[[31mred^[[0m\n+new ^Gbell^M\n"
    @test ns[2].meta["body"] == ns[2].raw                        # what C measures
    @test ns[2].meta["start"] == 1 && ns[2].meta["count"] == 2   # ranges untouched
    @test !any(occursin(r"[\x00-\x08\x0b-\x1f\x7f]", r.src) for r in W.rows(ns, 80))
    # A clean diff carries no such row.
    @test !any(n -> occursin("control", unstyled(n.header)),
               W.hunk_nodes("diff --git a/a.jl b/a.jl\n@@ -1 +1 @@\n-a\n+b\n", "u"))
    @test W.inert("a\tb\nc") == ("a\tb\nc", (cr = 0, ctl = 0, other = 0))
    @test W.inert("\x7f\u0085") == ("^?^E", (cr = 0, ctl = 2, other = 0))   # DEL, and C1
    # A carriage return is counted apart, and alone it is line endings, said
    # quietly; what prints nothing and is no control is counted and left.
    @test W.inert("a\r\nb\r\n") == ("a^M\nb^M\n", (cr = 2, ctl = 0, other = 0))
    crlf = W.ctlnode(last(W.inert("a\r\n")))
    @test occursin("line endings are \\r", unstyled(crlf.header))
    @test W.inert("a\u200bb\xff") == ("a\u200bb\xff", (cr = 0, ctl = 0, other = 2))
    @test occursin("2 other unprintable characters",
                   unstyled(W.ctlnode(last(W.inert("\u200b\ufeff"))).header))

    # The range-diff parser draws the same row for the same reason.
    rd = W.rangediff_nodes("1:  aaaaaaa ! 1:  bbbbbbb subj\n    @@ x\n    -\e[1mz\n")
    @test occursin("1 control character (", unstyled(rd[1].header))
    @test occursin("^[[1mz", rd[2].raw)

    # And GitHub's diff is asked for once, by the pull request's path, and
    # comes back with its escapes as they are; a failure's message is a reason
    # on a failed node, never a row printed onto the frame.
    it = W.Item(url = "u", ref = "o/r#1", repo = "o/r", number = 1, title = "t")
    calls = String[]
    answered(path) = (push!(calls, path); (0, txt, ""))
    @test W.fetch_diff(it; run = answered) == txt
    @test calls == ["/repos/o/r/pulls/1"]
    @test_throws W.FetchError W.fetch_diff(it; run = _ -> (1, "", "no pull requests found"))
    failed = W.diff_nodes(it; fresh = true, run = _ -> (1, "", "no pull requests found"))
    @test get(failed[1].meta, "failed", false) && failed[1].raw == "no pull requests found"
end

@testset "a tab is drawn as the columns it takes" begin
    # `textwidth('\t')` is 0, so a Makefile's diff - a tab at the head of every
    # recipe line - measured narrower than it drew, and the terminal's own
    # expansion tore the row. What prints has the spaces; the source behind
    # the row keeps the tab, for `y` and for a suggestion.
    @test W.detab("a\tb") == "a       b"
    @test W.detab("\tgcc\t-o") == "        gcc     -o"
    @test W.detab("abcdefgh\tx") == "abcdefgh        x"         # at a stop: a full one
    # Faces take no columns, and the spaces a tab becomes are in its faces.
    red = W.Face(foreground = W.SimpleColor(:red))
    @test ansi(W.detab(W.faced("ab", red) * "\tc")) == ansi(W.faced("ab", red) * "      c")
    @test ansi(W.detab(W.faced("a\tb", red))) == ansi(W.faced("a       b", red))
    @test W.detab("日本\tx") == "日本    x"                     # wide characters count two
    @test W.detab("plain") == "plain"
    txt = "diff --git a/Makefile b/Makefile\n@@ -1,2 +1,2 @@\n all:\n-\tgcc a.c\n+\tgcc -O2 a.c\n"
    ns = W.hunk_nodes(txt, "http://x")
    rs = [r for r in W.rows(ns, 80) if r.node == 1 && !r.header]
    # The marker is column 0, as `git diff` on a terminal has it, so the stop
    # is seven spaces on.
    @test unstyled(rs[2].text) == "-       gcc a.c"
    @test unstyled(rs[3].text) == "+       gcc -O2 a.c"
    @test rs[3].src == "+\tgcc -O2 a.c"
    # The word marks are byte ranges of the line as written, and survive the
    # expansion that follows them.
    word = [t for (t, f) in faces(rs[3].text) if f == W.THEME.diff_add_word]
    @test word == ["-O2 "]
    # And the widths agree with what the terminal will draw.
    @test width(rs[3].text) == length("+       gcc -O2 a.c")
    # A plain node - a log, a range-diff - is drawn the same way and copies
    # the same way.
    p = W.Node("h", "x\ty\n\tz", :plain, true)
    ls = W.nodelines(p, 80)
    @test ls == ["x       y", "        z"] && [s for (_, s) in p.srcs] == ["x\ty", "\tz"]
    # The suggestion `^r` fills in carries the tab, not the spaces.
    st = mkstate()
    st.nodes = ns; st.mode = :diff
    @test W.hunk_text(st, 1, 80, 4, 4) == ["\tgcc -O2 a.c"]     # row 1 is the header
end

@testset "the list says what is done" begin
    # Weight is the only thing on a row that can say this without costing a
    # column, and the list is two thousand rows of things somebody may or may
    # not have looked at. Unread is bold, read is plain, and the whole list was
    # dim before - which is what made the unread rows invisible among them.
    ENV["COLUMNS"], ENV["LINES"] = "150", "40"
    st = mkstate()
    st.sel = 2                              # so the cursor is on neither below
    unread, read_ = st.items[3], st.items[4]
    # Unread is what `seen_of` says: no stamp, or one from before it moved.
    st.done = Dict(read_.url => "2099-01-01T00:00:00Z")
    f = frame(st, 150, 40)
    lines = split(f, "\n")
    # Inside the list pane and nowhere else. The frame is drawn bold, the detail
    # beside it carries every weight there is, and the title bar names the
    # selected item too - so a row asked about the whole screen line would be
    # answered by any of the three. `│` is what a body row starts with, and the
    # cut at `leftw - 1` leaves the pane's own right border out of the answer.
    # As rows of faces, the border's cut off: what is inside the list pane.
    row(it) = (rs = W.render(st, 150, 40);
               r = first(r for r in rs if startswith(String(r), "│") &&
                                          occursin(it.ref, first(String(r), W.leftw(150))));
               W.rowtail(W.rowhead(r, W.leftw(150) - 1), W.leftw(150) - 3))
    @test faceon(W.THEME.bold, row(unread))
    @test !faceon(W.THEME.bold, row(read_))
    @test !faceon(W.THEME.dim, row(read_))       # nor dim, which is the whole point
    # A bell standing on an item is unread and in `rang`, as its `T`'s badge
    # is in the checkout picker; the rows without one are not.
    @test !faceon(W.THEME.rang, row(unread))
    st.rang = Set([read_.url])
    lines = split(frame(st, 150, 40), "\n")
    @test faceon(W.THEME.rang, row(read_)) && faceon(W.THEME.bold, row(read_))
    @test !faceon(W.THEME.rang, row(unread))
    st.focus = :detail                             # and kept in the quiet list
    lines = split(frame(st, 150, 40), "\n")
    @test faceon(W.THEME.rang, row(read_)) && faceon(W.THEME.quiet, row(read_))
    st.focus = :list; st.rang = Set{String}()
    lines = split(frame(st, 150, 40), "\n")
    # The cursor is a background now, the way the reading pane's line is: bold
    # is spoken for, and a bright-white bold row among bold rows is not a
    # cursor. It covers the row rather than the words on it.
    @test faceon(W.THEME.cursor_active_bg, row(st.items[st.sel]))
    @test !faceon(W.THEME.cursor_active_bg, row(unread)) &&
          !faceon(W.THEME.cursor_active_bg, row(read_))
    @test width(first(l for l in lines if faceon(W.THEME.cursor_active_bg, l))) == 150
    # And it stays lit with the keys on the reading side: it says which item
    # is being read - in the grey, where the reading pane's cursor is now in
    # the hue, so the coloured bar is where the keys are. The border says so
    # too, and the whole list going dim, weight and cursor still under it.
    st.focus = :detail
    lines = split(frame(st, 150, 40), "\n")
    @test faceon(W.THEME.cursor_bg, row(st.items[st.sel]))
    @test !faceon(W.THEME.cursor_active_bg, row(st.items[st.sel]))
    @test faceon(W.THEME.quiet, row(read_)) && faceon(W.THEME.quiet, row(unread))
    @test faceon(W.THEME.quiet, row(st.items[st.sel]))
    # The ANSI theme has no `quiet_bold`: bold over dim is the pair terminals
    # disagree about, so the weight goes rather than being drawn wrong. A
    # 256-colour theme names one, and the unread row keeps it in place of
    # `bold`, which there carries a foreground of its own.
    @test W.THEME.quiet_bold == W.Face() && !faceon(W.THEME.bold, row(unread))
    W.load_theme!(joinpath(W.ROOT, "themes", "github-dark-256.toml"))
    try
        lines = split(frame(st, 150, 40), "\n")
        @test W.THEME.quiet_bold != W.Face() && W.THEME.quiet_bold != W.THEME.bold
        @test faceon(W.THEME.quiet_bold, row(unread)) && !faceon(W.THEME.bold, row(unread))
        @test !faceon(W.THEME.quiet_bold, row(read_)) && faceon(W.THEME.quiet, row(read_))
    finally
        W.load_theme!(THEME_DEFAULT)
    end
    st.focus = :list
    lines = split(frame(st, 150, 40), "\n")
    # The import row keeps its dim, being the one row that is not an item.
    @test faceon(W.THEME.dim, first(l for l in lines if occursin("import an item",
                                                           unstyled(l))))
end

@testset "rules among the rows say when" begin
    # The day a timestamp fell on, against `at`'s: calendar days from midnight
    # where you are - twelve hours ago is yesterday when it was before
    # midnight - then weeks of seven of them, then the calendar's months and
    # years. A time after `at` is today.
    at = W.utc_of_local(W.Dates.DateTime(2026, 10, 14, 12, 0, 0))
    lab(t) = W.day_label(W.stamp(W.utc_of_local(t)), at)
    @test lab(W.Dates.DateTime(2026, 10, 14, 0, 0, 1)) == "today"
    @test lab(W.Dates.DateTime(2026, 10, 14, 23, 59)) == "today"
    @test lab(W.Dates.DateTime(2026, 10, 13, 23, 59)) == "yesterday"
    @test lab(W.Dates.DateTime(2026, 10, 12, 1, 0)) == "2 days ago"
    @test lab(W.Dates.DateTime(2026, 10, 8, 1, 0)) == "6 days ago"
    @test lab(W.Dates.DateTime(2026, 10, 7, 1, 0)) == "1 week ago"
    @test lab(W.Dates.DateTime(2026, 9, 1, 1, 0)) == "6 weeks ago"
    @test lab(W.Dates.DateTime(2026, 8, 14, 1, 0)) == "2 months ago"
    @test lab(W.Dates.DateTime(2025, 11, 30, 1, 0)) == "11 months ago"
    @test lab(W.Dates.DateTime(2025, 10, 1, 1, 0)) == "1 year ago"
    @test lab(W.Dates.DateTime(2020, 1, 1)) == "6 years ago"
    @test W.day_label("", at) == "" && W.day_label(nothing, at) == ""

    # In a list ordered by a clock, a rule above every row that starts a day,
    # reading that day, and none under the url order.
    st = mkstate(); st.focus = :list
    st.sort = :moved; W.refilter!(st; keeprow = false)
    at = W.utcnow()
    keys = [W.sortkey(it, st.touched, :moved) for it in st.items]
    @test issorted(keys; rev = true)
    labels = [W.day_label(k, at) for k in keys]
    expect = Pair{Int,String}[]
    for (i, l) in enumerate(labels)
        isempty(l) || (i > 1 && labels[i - 1] == l) || push!(expect, i => l)
    end
    @test length(expect) >= 2
    @test W.list_rules(st.items, st.touched, :moved, "", at) == expect
    @test isempty(W.list_rules(st.items, st.touched, :name, "", at))
    rule(l) = string("\u2500\u2500 ", l, " \u2500\u2500")
    lines = split(ansi(W.render_frame(st, 160, 60, at)), "\n")
    plain = unstyled.(lines)
    j = findfirst(l -> occursin(rule(labels[1]), l), plain)
    @test j !== nothing && occursin("import an item", plain[j - 1]) &&
          occursin(st.items[1].ref, plain[j + 1])
    @test faceon(W.THEME.dim, lines[j])
    @test st.listmap[1] == 0 && st.listmap[2] == -1 && st.listmap[3] == 1
    @test count(==(-1), st.listmap) == length(expect)
    @test [i for i in st.listmap if i > 0] == 1:length(st.items)
    st.sort = :name; W.refilter!(st; keeprow = false)
    plain = unstyled(ansi(W.render_frame(st, 160, 60, at)))
    @test !any(r -> occursin(rule(last(r)), plain), expect)
    @test st.listmap == 0:length(st.items)

    # `last refresh` is drawn where the rows that moved since the corpus was
    # fetched end - and not at all when none has, or when every row has.
    st.sort = :moved; W.refilter!(st; keeprow = false)
    st.refreshed = keys[2]
    older = findfirst(k -> k < keys[2], keys)
    rules = W.list_rules(st.items, st.touched, :moved, st.refreshed, at)
    @test (older => "last refresh") in rules
    @test count(r -> last(r) == "last refresh", rules) == 1
    @test occursin(rule("last refresh"), unstyled(ansi(W.render_frame(st, 160, 60, at))))
    st.refreshed = "2099-01-01T00:00:00Z"
    @test W.list_rules(st.items, st.touched, :moved, st.refreshed, at) == expect
    st.refreshed = "2000-01-01T00:00:00Z"
    @test W.list_rules(st.items, st.touched, :moved, st.refreshed, at) == expect
    st.refreshed = ""

    # The cursor's row is found through the rules, and a click on a rule
    # lands on the row it introduces; the import row is still the first.
    ctrl = W.Controller()
    W.render_frame(st, 160, 60, at)
    L = W.layout(st, 160, 60)
    @test st.sel == 1 && st.top == 1
    press(y, t) = W.onmouse!(st, W.MouseEvent(:press, 0, L.lx + 3, L.ly + y, 0), ctrl, t)
    @test press(1, 100.0) === :ok
    @test st.sel == 0
    @test press(2, 200.0) === :ok                  # the rule
    @test st.sel == 1
    @test press(3, 300.0) === :ok                  # item 1 itself
    @test st.sel == 1
    @test W.clicked_item([0, -1, 1, 2, -1, 3], 5, 3) == 3
    @test W.clicked_item([0, -1, 1, 2, -1, 3], 7, 3) == 3
    @test W.clicked_item([0, -1, 1, 2, -1, 3], 0, 3) == 0
    # The selection stays in view with the rules counted: the last row's
    # drawn row is further down than its index.
    st.sel = length(st.items)
    lines = unstyled.(split(ansi(W.render_frame(st, 160, 20, at)), "\n"))
    @test any(l -> occursin(st.items[end].ref, l), lines)
    @test st.top > 1
end

@testset "a pane that runs past its box draws a thumb on its right border" begin
    st = mkstate(); st.focus = :list
    mr = TermInput.boxstyle().mid.right
    th = W.TermIFrame.thumbglyph(mr)
    function edge(h)
        lines = unstyled.(split(ansi(W.render_frame(st, 160, h)), "\n"))
        L = W.layout(st, 160, h)
        # All of it, even where the metadata pane is over the list's foot.
        [collect(lines[y])[L.lx + L.lw - 1] for y in (L.ly + 1):(L.ly + L.lh - 2)]
    end
    # A short screen: the list is longer than its box, and the thumb is at
    # the top with the list, a share of the border, the rest of it the border.
    e = edge(20)
    @test first(e) == th && last(e) == mr && 0 < count(==(th), e) < length(e)
    # At the bottom when the list is.
    st.sel = length(st.items)
    e = edge(20)
    @test first(e) == mr && last(e) == th
    # Everything fits: no thumb.
    st.sel = 1
    @test all(==(mr), edge(200))
    # And none when the config says not.
    W.SCROLLBAR[] = false
    try
        @test all(==(mr), edge(20))
    finally
        W.SCROLLBAR[] = true
    end
    @test W.panethumb(1, 10, 10) == 1:0 && W.panethumb(1, 10, 20) == 1:5
end

@testset "the sign of life is one corner cell" begin
    # One small write: the cursor saved, the focused pane's top-right corner
    # drawn in the lit chrome or the quiet, the cursor put back. The list's
    # corner while the list has the keys, the detail's when it does.
    st = mkstate(); st.focus = :list
    W.render_frame(st, 160, 50)
    L = W.layout(st, 160, 50)
    corner = string(TermInput.boxstyle().top.right)
    line, lit = W.pulse(st, 160, 50, true)
    @test line == L.ly
    @test startswith(lit, string("\e7\e[", L.ly, ";", L.lx + L.lw - 1, "H")) && endswith(lit, "\e8")
    @test occursin(corner, lit) && length(lit) < 64
    quiet = last(W.pulse(st, 160, 50, false))
    @test quiet != lit && occursin(corner, quiet)
    @test faceon(TermInput.CHROME[].strong, lit) && faceon(TermInput.CHROME[].quiet, quiet)
    # And it is the cell the frame drew there, so the two agree.
    line = split(ansi(W.render_frame(st, 160, 50)), "\n")[L.ly]
    @test collect(unstyled(line))[L.lx + L.lw - 1] == only(corner)
    st.focus = :detail
    @test first(W.pulse(st, 160, 50, true)) == L.ry
    @test startswith(last(W.pulse(st, 160, 50, true)),
                     string("\e7\e[", L.ry, ";", L.rx + L.rw - 1, "H"))
    # Nowhere to put one on a view that has none.
    @test W.pulse(W.HelpView(), 160, 50, true) === nothing

    # Wanted unless the config says not.
    @test W.liveness(Dict{String,Any}())
    @test W.liveness(Dict{String,Any}("liveness" => true))
    @test !W.liveness(Dict{String,Any}("liveness" => false))
    @test W.liveness() isa Bool

    # The tick queues one event at a time, like a wake, and none when the
    # loop is not running.
    ctrl = W.Controller()
    @test !W.pulse!(ctrl)
    ctrl.running = true
    @test W.pulse!(ctrl) && W.pulse!(ctrl) && ctrl.pulsed
    @test take!(ctrl.events) isa W.PulseEvent && !isready(ctrl.events)
    ctrl.running = false
end

@testset "? is the footer's other half" begin
    # A dialog on the stack, from wherever the cursor is: the filter pane, the
    # import row and an empty list are the places a key that needs telling is
    # most wanted, and every other per-item key is behind the guard that
    # swallows them there.
    for setup in (identity, s -> (s.lmode = :filters; s), s -> (s.sel = 0; s),
                  s -> (s.focus = :detail; s))
        st = setup(mkstate())
        ctrl = W.Controller()
        @test W.handle!(st, Int('?'), ctrl) === :ok
        @test last(ctrl.stack) isa W.HelpView
        empty!(ctrl.stack)
    end
    ctrl = W.Controller()
    v = W.HelpView()
    # The box is a whole frame like every render, and every key in the
    # README's table is in it - the table is the same list, kept by hand, and
    # this is what notices one falling behind the other.
    for (w, h) in ((80, 24), (120, 60), (200, 50), (60, 10))
        f = frame(v, w, h)
        ls = split(f, "\n")
        @test length(ls) == h
        @test all(width(l) == w for l in ls)
    end
    said = join((e isa String ? e : string(e[1], " ", e[2]) for e in W.HELP), "\n")
    table = false
    for line in eachline(joinpath(W.ROOT, "README.md"))
        table |= line == "| key | | |"
        table && isempty(line) && break
        m = match(r"^\| (.*?) \| ", line)
        (table && m !== nothing) || continue
        for key in eachmatch(r"`([^`]+)`", m[1])
            @test occursin(key[1], said)
        end
    end
    @test table
    # Tall enough to hold it all, any key closes it - `q` included, which here
    # is the key most likely to be pressed by accident and must not end the
    # program from inside a box about keys.
    ENV["COLUMNS"], ENV["LINES"] = "120", "60"
    for k in (Int('q'), Int('?'), 27, 13, Int('x'))
        @test W.handle!(W.HelpView(), k, ctrl) === :pop
    end
    # On a short screen it scrolls, and the scroll keys are the browser's own.
    ENV["COLUMNS"], ENV["LINES"] = "120", "20"
    n = length(W.help_rows(W.dialogbox(120; width = 96).iw))
    @test n > W.help_page(20)
    @test W.handle!(v, Int('j'), ctrl) === :ok && v.top == 2
    @test W.handle!(v, Int('G'), ctrl) === :ok && v.top == n - W.help_page(20) + 1
    @test occursin(string(n, " of ", n), unstyled(frame(v, 120, 20)))
    @test W.handle!(v, Int('g'), ctrl) === :ok && v.top == 1
    @test W.handle!(v, Int(' '), ctrl) === :ok && v.top == 1 + W.help_page(20)
    @test W.handle!(v, Int('k'), ctrl) === :ok && v.top == W.help_page(20)
    @test W.onmouse!(v, W.MouseEvent(:wheelup, 0, 1, 1, 0), ctrl) === :ok && v.top == W.help_page(20) - 3
    @test W.onmouse!(v, W.MouseEvent(:press, 0, 1, 1, 0), ctrl) === :pop
    @test W.handle!(v, Int('x'), ctrl) === :pop
end

@testset "the words that changed inside a line are marked" begin
    # Tokens, by longest common subsequence: the renamed identifier and
    # nothing else, on both sides, as byte ranges into each line.
    sc, a, b = W.word_marks("    foo(bar, baz)", "    foo(qux, baz)")
    @test a == [9:11] && b == [9:11] && sc > 0.5
    # Adjacent changed tokens are one range; a change at the end is found.
    _, a, b = W.word_marks("x = a + b", "x = a - b + c")
    @test a == [7:7] && b == [7:7, 10:13]
    # A rewrite is not an edit: two lines with little in common mark nothing
    # rather than most of both.
    @test W.word_marks("return nothing", "for i in 1:n") == (0.0, [], [])
    @test W.word_marks("", "anything") == (0.0, [], [])
    # Likeness is by words, over the shorter line: JuliaLang/julia#63192.
    # An append is the clearest edit there is, and punctuation in common
    # does not make two lines alike - nor does it stop these two being so.
    sc, a, b = W.word_marks("        else",
                            "        else # this branch may not be needed, from before current keyword argument handling")
    @test sc == 1.0 && a == [] && b == [13:91]
    sc, a, b = W.word_marks("        code = frame.linfo", "        code = StackTraces.frame_mi(frame)")
    @test sc >= 0.5 && a == [21:26] && b == [16:36, 42:42]
    @test W.word_marks("}", "};")[1] == 1.0                 # no words: on what it has
    # No words against words is nothing in common, not one brace of one:
    # JuliaLang/julia#64020 paired `}` with a line of forty tokens and
    # marked all of it but the brace.
    @test W.word_marks("    }", "    LI->setMetadata(LLVMContext::MD_align, { OP });") == (0.0, [], [])
    @test W.word_marks("            if (align >= 1) {", "        }") == (0.0, [], [])
    # String indices, not bytes: a token ending in a three-byte character -
    # JuliaLang/julia#63006 has `x₃` - ends at the index of that character,
    # where `markwords` can cut; its last byte is the middle of it, and the
    # diff view of that PR threw on every frame.
    a, b = "f(x₃) + x₃", "f(x₃) - y₃"
    _, ra, rb = W.word_marks(a, b)
    @test ra == [9:9, 11:12] && rb == [9:9, 11:12]
    marked(l, rs) = first.(faces(W.markwords(l, rs, W.Face(inverse = true))))
    @test marked(a, ra) == ["+", "x₃"]
    @test marked(b, rb) == ["-", "y₃"]
    _, ra, rb = W.word_marks("s = x₃", "s = x₃y")
    @test ra == [5:6] && rb == [5:9]                         # `x₃` ends at 6, not byte 8

    # A run of deletions and a run of as many additions pair up line for
    # line; context gets nothing.
    lines = [" ctx", "-a = 1", "-b = 2", "+a = 10", "+b = 2", " more"]
    ws = W.hunk_words(lines)
    @test ws[2] == [6:6] && ws[4] == [6:7]         # `1` → `10`, past the marker
    @test isempty(ws[3]) && isempty(ws[5])          # `b = 2` did not change
    @test all(isempty, ws[[1, 6]])
    # Unequal runs pair by likeness, in order: the one line that became
    # two is marked against the one of the two it became, and a line with
    # no line like it - `-gone` against `+x`, `+y` - is left alone.
    lines = ["-gone", "+x", "+y", " ctx",
             "-total = sum(xs)", "+n = length(xs)", "+total = sum(xs) / n"]
    ws = W.hunk_words(lines)
    @test all(isempty, ws[1:4])
    @test isempty(ws[6])                                # `n = length(xs)` is new
    @test ws[5] == [] && ws[7] == [17:20]               # ` / n` added at the end
    # And the other way about: two lines that became one.
    ws = W.hunk_words(["-a = f(x)", "-b = g(y)", "+b = g(y, z)"])
    @test isempty(ws[1]) && ws[2] == [] && ws[3] == [9:11]
    # A bare `}` is not the likest line to one that ends in a brace.
    ws = W.hunk_words(["-} else {", "+}", "+} else if (y) {"])
    @test ws[1] == [] && isempty(ws[2]) && ws[3] == [9:15]

    # Drawn in the word role inside the line's colour, and closed by what
    # ends a background alone, so the cursor's background over the row is
    # re-armed by `hlrow` and the line's own colour runs on.
    keep = W.THEME.diff_add, W.THEME.diff_add_word
    add, word = W.parse_face("green"), W.parse_face("on 22")
    W.THEME.diff_add, W.THEME.diff_add_word = add, word
    try
        @test faces(W.diffline("+a = 10", [6:7])) == ["+a = 10" => add, "10" => word]
        @test faces(W.diffline("+a = 10")) == ["+a = 10" => add]
        @test unstyled(W.diffline("+a = 10", [6:7])) == "+a = 10"
        # The word's background over the line's colour, and the line's colour
        # on after it.
        @test ansi(W.diffline("+a = 10", [6:7])) ==
              ansi(W.faced("+a = ", add) * W.faced(W.faced("10", word), add))
    finally
        W.THEME.diff_add, W.THEME.diff_add_word = keep
    end
    # A node of the two lines renders with the marks and copies without them.
    n = W.Node("a.jl  @@ 1,2 @@", "-a = 1\n+a = 10", :diff, true)
    merge!(n.meta, Dict{String,Any}("file" => "a.jl", "start" => 1, "count" => 2,
                                    "ostart" => 1, "ocount" => 2, "up" => 0, "down" => 0))
    rs = W.rows([n], 60)
    @test any(r -> r.src == "+a = 10", rs)
end

@testset "a block of lines moved whole is marked moved, on both sides" begin
    # Nine lines leave a.jl and land in b.jl as they were; the blank after
    # them leaves a.jl and lands nowhere. As `git diff --color-moved` marks
    # it (checked against git 2.54 on 2026-10-27): the block on both sides,
    # the stray blank not.
    fn = ["function helper_one(x)", "    y = x + 1", "    z = y * 2",
          "    return z + helper_two(y)", "end", "", "function helper_two(y)",
          "    return y - 1", "end"]
    txt = "diff --git a/lib/a.jl b/lib/a.jl\n--- a/lib/a.jl\n+++ b/lib/a.jl\n" *
          "@@ -1,13 +1,3 @@\n" * join("-" .* fn, "\n") * "\n-\n function main()\n" *
          "     println(helper_one(3))\n end\n" *
          "diff --git a/lib/b.jl b/lib/b.jl\n--- a/lib/b.jl\n+++ b/lib/b.jl\n" *
          "@@ -1,2 +1,11 @@\n module B\n" * join("+" .* fn, "\n") * "\n end\n"
    ns = W.hunk_nodes(txt, "u")
    mv(n) = sort(collect(keys(n.meta["moved"])))
    @test length(ns) == 2
    @test mv(ns[1]) == 1:9 && mv(ns[2]) == 2:10
    # Moved as they were: nothing in them to mark.
    @test all(isempty, values(ns[1].meta["moved"]))
    # The counts on the header are still what the hunk adds and takes away.
    @test unstyled(ns[1].header) == "lib/a.jl  @@ 1,3 @@  +0 -10"
    # Too little to be a move: `end` out here and in there is a coincidence,
    # and so is a block of under twenty letters and digits.
    ns = W.hunk_nodes("diff --git a/a b/a\n@@ -1,2 +1,1 @@\n-end\n-x = 1\n y\n" *
                      "diff --git a/b b/b\n@@ -1,1 +1,3 @@\n y\n+end\n+x = 1\n", "u")
    @test !any(n -> haskey(n.meta, "moved"), ns)
    # A block broken on the other side is two blocks, and each is measured
    # on its own: the one line of it that moved alone is not marked.
    long = ["a_long_enough_identifier_one = 1", "another_long_enough_identifier = 2"]
    ns = W.hunk_nodes("diff --git a/a b/a\n@@ -1,3 +1,0 @@\n-" * long[1] * "\n-" * long[2] *
                      "\n-short_line = 3\n" *
                      "diff --git a/b b/b\n@@ -1,0 +1,3 @@\n+" * long[1] * "\n+" * long[2] *
                      "\n+other\n+short_line = 3\n", "u")
    @test mv(ns[1]) == [1, 2] && mv(ns[2]) == [1, 2]
    # Within one hunk too, and from either side first.
    ns = W.hunk_nodes("diff --git a/a b/a\n@@ -1,4 +1,4 @@\n+" * long[1] * "\n+" * long[2] *
                      "\n x\n-" * long[1] * "\n-" * long[2] * "\n", "u")
    @test mv(ns[1]) == [1, 2, 4, 5]

    # A function is seldom moved untouched. Re-indented on the way into a
    # module, it is the same block with nothing in it to read; a line edited
    # on the way rides along with the move, alike to its pair, and the words
    # that differ are marked on both sides - the first line of the block as
    # well, which no exact line could seed. The blank between is the same
    # line too. And the twenty letters are the exact lines': two lines of
    # the same shape with every word changed are not a move.
    fn2 = copy(fn); fn2[1] = "function helper_one(x, w)"; fn2[4] = "    return z + helper_two(y) + w"
    txt = "diff --git a/lib/a.jl b/lib/a.jl\n@@ -1,13 +1,3 @@\n" * join("-" .* fn, "\n") *
          "\n-\n function main()\n" *
          "diff --git a/lib/b.jl b/lib/b.jl\n@@ -1,2 +1,11 @@\n module B\n" *
          join("+    " .* fn2, "\n") * "\n end\n"
    ns = W.hunk_nodes(txt, "u")
    @test mv(ns[1]) == 1:9 && mv(ns[2]) == 2:10
    a, b = ns[1].meta["moved"], ns[2].meta["moved"]
    # `(x)` → `(x, w)`: the `, w` is new on the `+` side and nothing is gone
    # on the `-`; marker and indentation counted, as the lines are drawn.
    @test isempty(a[1]) && length(b[2]) == 1 && ("+    " * fn2[1])[b[2][1]] == ", w"
    @test isempty(a[4]) && length(b[5]) == 1 && ("+    " * fn2[4])[b[5][1]] == " + w"
    @test all(k -> isempty(a[k]), (2, 3, 5, 6, 7, 8, 9)) && all(k -> isempty(b[k]), 3:4)
    ns = W.hunk_nodes("diff --git a/a b/a\n@@ -1,2 +1,0 @@\n-alpha_one = beta_one(gamma_one)\n" *
                      "-delta_one = epsilon_one(zeta_one)\n" *
                      "diff --git a/b b/b\n@@ -1,0 +1,2 @@\n+alpha_two = beta_two(gamma_two)\n" *
                      "+delta_two = epsilon_two(zeta_two)\n", "u")
    @test !any(n -> haskey(n.meta, "moved"), ns)

    # Drawn in the moved role, whichever side, with no word marked; the
    # lines around a moved one pair as if it were not there. And `[` moving
    # the body down by its context moves the marks with it.
    keep = W.THEME.diff_add, W.THEME.diff_moved, W.THEME.diff_add_word, W.THEME.diff_moved_word
    add, yel, word, yword = W.parse_face.(("green", "yellow", "on 22", "on 58"))
    W.THEME.diff_add, W.THEME.diff_moved, W.THEME.diff_add_word, W.THEME.diff_moved_word =
        add, yel, word, yword
    none = UnitRange{Int}[]
    try
        @test faces(W.diffline("+a = 10", [6:7], none)) == ["+a = 10" => yel]
        @test faces(W.diffline("-a = 10", none, none)) == ["-a = 10" => yel]
        @test faces(W.diffline("-a = 10", none, [6:7])) == ["-a = 10" => yel, "10" => yword]
        @test faces(W.diffline("+a = 10", [6:7], nothing)) == ["+a = 10" => add, "10" => word]
        lines = ["-moved_whole_line_one = f(x)", "-a = 1", "+moved_whole_line_one = f(x)",
                 "+a = 10"]
        ws = W.hunk_words(lines, (1, 3))
        @test isempty(ws[1]) && isempty(ws[3]) && ws[2] == [6:6] && ws[4] == [6:7]
        n = W.Node("a  @@ 1,2 @@", "-a = 1\n+" * long[1] * "\n+a = 10", :diff, true)
        merge!(n.meta, Dict{String,Any}("file" => "a", "start" => 1, "count" => 2,
                                        "ostart" => 1, "ocount" => 1, "up" => 0, "down" => 0,
                                        "moved" => Dict(2 => [3:4])))
        rs = W.rows([n], 60)
        @test faces(rs[findfirst(r -> r.src == "+" * long[1], rs)].text) ==
              ["+" * long[1] => yel, long[1][2:3] => yword]
        @test faces(rs[findfirst(r -> r.src == "+a = 10", rs)].text) == ["+a = 10" => add, "10" => word]
        @test W.hunk_moved(n) == Dict(2 => [3:4])
        n.meta["up"] = 3
        @test W.hunk_moved(n) == Dict(5 => [3:4])
    finally
        W.THEME.diff_add, W.THEME.diff_moved, W.THEME.diff_add_word, W.THEME.diff_moved_word = keep
    end
end

@testset "a renamed file keeps both names on its header" begin
    # As `git diff --stat` writes a rename: what the two share outside the
    # braces, cut at a `/`, and `old => new` whole when they share nothing.
    @test W.rename_name("arch/i386/Makefile", "arch/x86/Makefile") == "arch/{i386 => x86}/Makefile"
    @test W.rename_name("foo/bar.c", "foo/sub/bar.c") == "foo/{ => sub}/bar.c"
    @test W.rename_name("foo/sub/bar.c", "foo/bar.c") == "foo/{sub => }/bar.c"
    @test W.rename_name("a.c", "b/a.c") == "a.c => b/a.c"
    @test W.rename_name("x/a.c", "y/b.c") == "x/a.c => y/b.c"
    @test W.rename_name("src/x/a.c", "src/y/a.c") == "src/{x => y}/a.c"
    @test W.rename_name("src/a.c", "src/b.c") == "src/{a.c => b.c}"
    @test W.rename_name("", "a/b") == "a/b"
    @test W.rename_name("a/b", "a/b") == "a/b"

    txt = "diff --git a/arch/i386/Makefile b/arch/x86/Makefile\nsimilarity index 60%\n" *
          "rename from arch/i386/Makefile\nrename to arch/x86/Makefile\n" *
          "index e2ff67a..a96e9ee 100644\n--- a/arch/i386/Makefile\n+++ b/arch/x86/Makefile\n" *
          "@@ -1,3 +1,3 @@\n all: build\n-\tx\n+\ty\n" *
          "diff --git a/old name.jl b/new name.jl\nsimilarity index 100%\n" *
          "rename from old name.jl\nrename to new name.jl\n" *
          "diff --git a/lib/c.jl b/lib/d.jl\nsimilarity index 90%\ncopy from lib/c.jl\n" *
          "copy to lib/d.jl\n--- a/lib/c.jl\n+++ b/lib/d.jl\n@@ -1 +1 @@\n-a\n+b\n" *
          "diff --git a/e.jl b/e.jl\n--- a/e.jl\n+++ b/e.jl\n@@ -1 +1 @@\n-a\n+b\n"
    ns = W.hunk_nodes(txt, "u")
    @test length(ns) == 4
    # The header says both; `file` is the new name, which is what the
    # checkout and GitHub's comments know it by.
    @test unstyled(ns[1].header) == "arch/{i386 => x86}/Makefile  @@ 1,3 @@  +1 -1"
    @test ns[1].meta["file"] == "arch/x86/Makefile"
    @test ns[1].meta["oldfile"] == "arch/i386/Makefile"
    # Moved whole: a header alone, so the move is on screen at all. No
    # `file`, so nothing takes it for a hunk.
    @test unstyled(ns[2].header) == "old name.jl => new name.jl  renamed"
    @test !haskey(ns[2].meta, "file") && !ns[2].open && ns[2].raw == ""
    @test unstyled(ns[3].header) == "lib/{c.jl => d.jl}  @@ 1,1 @@  +1 -1"
    # Said once, and not carried to the file after.
    @test unstyled(ns[4].header) == "e.jl  @@ 1,1 @@  +1 -1"
    @test !haskey(ns[4].meta, "oldfile")
    # The pin over a scrolled hunk says both names too.
    st = mkstate()
    st.mode = :diff
    st.nodes = ns
    rs = W.rows(ns, 80)
    h = rs[findfirst(r -> r.node == 1 && r.header && r.part == 0, rs)]
    @test startswith(unstyled(W.pin_row(st, h, 80).text), "▾ arch/{i386 => x86}/Makefile  +1 -1")
    # The rename alone is stepped over by what walks hunks: it is no hunk to
    # widen, and the size of the diff counts it as nothing.
    @test W.diff_size(ns) == (3, 3)
    @test W.stuck_header(ns, rs, findfirst(r -> r.node == 2, rs), 0) == 0
end

@testset "a pane says when it was loaded on its border, not in the status" begin
    now = W.DateTime(2026, 9, 24, 15, 0)
    t = W.datetime2unix(W.DateTime(2026, 9, 24, 14, 2))
    @test W.load_stamp(t, now) == "loaded 14:02"
    @test W.load_stamp(t, now; reloading = true) == "loaded 14:02 \u00b7 reloading \u2026"
    @test W.load_stamp(t, now; failed = true) == "loaded 14:02 \u00b7 re-read failed"
    @test W.load_stamp(0.0, now; loading = true) == "loading \u2026"
    @test W.load_stamp(0.0, now) == ""
    # Another day says which.
    @test W.load_stamp(t - 86400, now) == "loaded 2026-09-23 14:02"

    # Into the bottom border, right-aligned, and the box keeps its size.
    box = W.TermIFrame.bordered(["a"], 40, 4, "t"; focused = false)
    was = width.(box)
    W.footer!(box, "loaded 14:02")
    @test width.(box) == was
    @test endswith(unstyled(box[end]), "─ loaded 14:02 ─╯")
    @test startswith(unstyled(box[end]), "╰─")
    # A label that does not fit leaves the border alone.
    tiny = W.TermIFrame.bordered(["a"], 10, 3, "t"; focused = false)
    @test W.footer!(copy(tiny), "loaded 2026-09-23 14:02") == tiny

    # In the frame: the thread landed from a copy made at `t`, and a key that
    # has something to say is not written over by a load it started.
    st = mkstate()
    st.nodes = [W.Node("someone  2026-09-02", "text", :md, true)]
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    st.loadedat = t
    @test occursin("loaded 14:02", unstyled(ansi(W.render_frame(st, 160, 50, now))))
    st.quiet = true; st.pendkey = st.loaded
    @test occursin("reloading", unstyled(ansi(W.render_frame(st, 160, 50, now))))
    ls = split(ansi(W.render_frame(st, 160, 50, now)), "\n")
    @test length(ls) == 50 && all(width(l) == 160 for l in ls)
end

@testset "the size of the change is on the pane's top border" begin
    # Into the top border, right-aligned, the title kept and the box its size.
    box = W.TermIFrame.bordered(["a"], 40, 4, "diff  r#1"; focused = false)
    was = width.(box)
    W.header!(box, W.size_label((12, 3)))
    @test width.(box) == was
    @test startswith(unstyled(box[1]), "╭─ diff  r#1 ─")
    @test endswith(unstyled(box[1]), "─ +12 -3 ─╮")
    @test faceon(W.THEME.diff_add, box[1]) && faceon(W.THEME.diff_del, box[1])
    # A title that leaves no room leaves the border alone, and so does no size.
    tiny = W.TermIFrame.bordered(["a"], 16, 3, "diff  r#1"; focused = false)
    @test W.header!(copy(tiny), W.size_label((12, 3))) == tiny
    @test W.header!(copy(box), W.size_label(nothing)) == box

    # Under `d` it is the hunks on screen, added up - a comment hung among
    # them is not one - and whatever else is on the first node.
    txt = "diff --git a/a.jl b/a.jl\n--- a/a.jl\n+++ b/a.jl\n@@ -1,2 +1,3 @@\n" *
          " same\n-old\n+new\n+more\n@@ -9,2 +10,1 @@\n keep\n-gone\n" *
          "diff --git a/b.jl b/b.jl\n--- a/b.jl\n+++ b/b.jl\n@@ -1 +1 @@\n-x\n+y\n"
    ns = W.hunk_nodes(txt, "http://x")
    @test W.diff_size(ns) == (3, 3)
    @test W.diff_size(vcat(W.Node("a comment", "+1", :md, true), ns)) == (3, 3)
    # A thread carries the whole pull request's on its first node; a pane with
    # neither - an issue, a range-diff, the checks - says nothing.
    th = [W.Node("someone opened this", "text", :md, true)]
    @test W.diff_size(th) === nothing && W.diff_size(W.Node[]) === nothing
    th[1].meta["lines"] = (120, 7)
    @test W.diff_size(th) == (120, 7)
    @test W.diff_size(W.rangediff_nodes("1:  aaaaaaa ! 1:  bbbbbbb subj\n    @@ x\n    -+z\n")) === nothing

    # In the frame, on the detail pane's own border.
    st = mkstate()
    st.nodes = th
    top(st) = first(l for l in split(unstyled(ansi(W.render_frame(st, 160, 50))), "\n")
                    if occursin("comments  ", l))
    @test endswith(top(st), "─ +120 -7 ─╮")
    st.mode = :diff
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    st.nodes = ns
    @test endswith(first(l for l in split(unstyled(ansi(W.render_frame(st, 160, 50))), "\n")
                         if occursin("diff  ", l)), "─ +3 -3 ─╮")
    ls = split(ansi(W.render_frame(st, 160, 50)), "\n")
    @test length(ls) == 50 && all(width(l) == 160 for l in ls)
end

@testset "a hunk header carries git's function context" begin
    # What follows the second `@@` is the line git found above the hunk - the
    # one `diff -p` prints - and it comes from a checkout and from GitHub's
    # copy alike, so it is read off the header rather than guessed.
    txt = "diff --git a/a.jl b/a.jl\n--- a/a.jl\n+++ b/a.jl\n" *
          "@@ -10,3 +10,3 @@ function foo(x)\n ctx\n-old\n+new\n" *
          "@@ -40,2 +40,2 @@\n-a\n+b\n"
    ns = W.hunk_nodes(txt, "http://x")
    @test ns[1].meta["func"] == "function foo(x)"
    @test unstyled(ns[1].header) == "a.jl  @@ 10,3 @@  +1 -1"
    @test ns[2].meta["func"] == ""
    @test unstyled(ns[2].header) == "a.jl  @@ 40,2 @@  +1 -1"
    # On a row of its own under the header, a header row and not a line of the
    # hunk, with its column 0 where the hunk's lines have theirs.
    rs = [r for r in W.rows(ns, 70) if r.node == 1]
    @test [rstrip(unstyled(r.text), [' ', '─']) for r in rs] ==
          ["▾ a.jl  @@ 10,3 @@  +1 -1", " function foo(x)", " ctx", "-old", "+new"]
    @test rs[2].header && rs[2].part == 1 && !rs[3].header
    @test count(r -> r.node == 2 && r.header, W.rows(ns, 70)) == 2   # blank, header
    # The tally and the widening marks go on the same header, and neither
    # loses the rest: the widening used to drop the counts. Widened upwards,
    # the function row goes: the line it named is no longer the one above.
    ns[1].meta["tally"] = W.row("  💬1"); ns[1].meta["up"] = 2
    @test unstyled(W.hunk_header(ns[1])) == "a.jl  @@ 10,3 @@  +1 -1  ↑2  💬1"
    @test [unstyled(r.text) for r in W.rows(ns, 70) if r.node == 1][2] == " ctx"
    ns[1].meta["up"] = 0; ns[1].meta["down"] = 4
    @test [unstyled(r.text) for r in W.rows(ns, 70) if r.node == 1][2] == " function foo(x)"
end

@testset "the hunk's header is pinned over the pane while it is scrolled" begin
    body = join(vcat(["-old$i" for i in 1:3], [" ctx$i" for i in 1:30]), "\n")
    txt = "diff --git a/a.jl b/a.jl\n@@ -1,33 +1,30 @@ function foo(x)\n" * body * "\n" *
          "diff --git a/b.jl b/b.jl\n@@ -1 +1 @@\n-x\n+y\n"
    st = mkstate(); st.mode = :diff; st.focus = :detail
    st.nodes = W.hunk_nodes(txt, "http://x")
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    it = st.items[st.sel]
    pane() = unstyled.(W.detail_pane(st, it, 60, 12, true))
    # The header on screen is not pinned, and nothing is while it is.
    st.nrow = 1
    p = pane()
    @test st.stuck == 0 && occursin("a.jl  @@ 1,30 @@  +0 -3", p[2 + st.hdr])
    @test occursin(" function foo(x)", p[3 + st.hdr])
    # Scrolled into the hunk, the top row of the pane says which hunk, by its
    # file and its function - and not by its range, which would read as the
    # hunk starting under it when its first rows are what scrolled off.
    st.nrow = 25
    p = pane()
    @test st.stuck == 1 && st.ntop > st.hdr + 1
    @test occursin("▾ a.jl  function foo(x)  +0 -3", p[2]) && !occursin("@@", p[2])
    @test occursin("ctx", p[3])
    # And the cursor on the row the pin would cover moves the window up one,
    # so the row the keys are on is never hidden.
    top = st.ntop
    st.nrow = top - st.hdr
    p = pane()
    @test st.ntop == top - 1 && st.stuck == 1
    @test occursin("▾ a.jl  function", p[2]) && occursin(" ctx$(st.nrow - 5)", p[3])
    # From the next hunk's rows the pin is the hunk above: the second header is
    # on screen, the first is what the top row is scrolled into.
    st.nrow = length(W.rows(st.nodes, 56))
    p = pane()
    @test st.stuck == 1 && occursin("▾ a.jl  function", p[2])
    @test any(l -> occursin("b.jl  @@ 1,1 @@", l), p)
    # A click on the pinned row lands on the header it shows - on a screen
    # short enough that the hunk does not fit it whole.
    ENV["COLUMNS"], ENV["LINES"] = "160", "20"
    st.nrow = 25
    frame(st, 160, 20)
    L = W.layout(st, 160, 20)
    ctrl = W.Controller()
    @test st.stuck == 1
    W.onmouse!(st, W.MouseEvent(:press, 0, L.rx + 4, L.ry + 1, 0), ctrl)
    @test st.nrow == 1
    # A thread hung under the hunk pins the hunk's header too.
    st.nodes = W.hunk_nodes(txt, "http://x")
    c = W.Node("someone  2026-09-02", join(["a line $i" for i in 1:20], "\n\n"), :md, true, 1)
    c.meta["comment_id"] = 7
    insert!(st.nodes, 2, c)
    rs = W.rows(st.nodes, 56)
    st.nrow = findlast(r -> r.node == 2, rs)
    p = pane()
    @test st.stuck == 1 && occursin("▾ a.jl  function", p[2])
    # The thread pane has no hunks, and pins nothing.
    st.mode = :comments; st.nodes = mkstate().nodes; st.nrow = 6
    pane()
    @test st.stuck == 0
end

@testset "the metadata pane holds its tallest, so the list does not jump" begin
    # Sized to each item, the list above it changed height on nearly every
    # `j`, and its window and its scroll bar's thumb with it.
    st = mkstate()
    (w, h) = (160, 50)
    lens = [length(W.meta_lines(st, it, W.metaw(w))) for it in st.items]
    cap = W.layout(w, h, 0).lh + W.layout(w, h, 0).mh
    cap = cap ÷ 2 - 2
    short = argmin(lens)
    mid = findfirst(n -> lens[short] < n <= cap, lens)
    tall = argmax(lens)
    @test mid !== nothing && lens[tall] > cap     # the snapshot has all three
    st.sel = mid; frame(st, w, h)
    @test st.metahold == lens[mid]
    lh = W.layout(st, w, h).lh
    st.sel = short; frame(st, w, h)
    @test st.metahold == lens[mid]                # held, not shrunk
    @test W.layout(st, w, h).lh == lh             # so the list kept its height
    # Never past half the column: past it, the pane is drawn up over the foot
    # of the list while its item is selected, and the list keeps its height.
    st.sel = tall; st.top = 1
    f = split(frame(st, w, h), "\n")
    @test st.metahold == cap
    @test st.nmeta == lens[tall]
    L = W.layout(st, w, h)
    slot = W.layout(w, h, cap)
    @test L.lh == slot.lh
    @test L.my < L.ly + L.lh                      # over the list
    @test L.my + L.mh == slot.my + slot.mh        # from the slot's bottom
    @test L.lvh == L.lh - 2 - (L.mh - slot.mh)
    @test length(f) == h && all(width(l) == w for l in f)
    # The cursor is kept in the rows it leaves showing, which is where its row
    # was drawn; and a click on the pane there is the pane's, not the list's.
    at = findfirst(==(st.sel), st.listmap) - st.top + 1
    @test 1 <= at <= L.lvh
    @test occursin(st.items[tall].ref, f[L.ly + at])
    @test W.hitpane(L, 3, L.my + 1)[1] === :meta
    @test W.hitpane(L, 3, L.my) === nothing       # its border is not a list row
    # Over the list a column short of it, whose border shows beside it to
    # its corner; there the pane steps back out to the list's width.
    bx = TermInput.boxstyle()
    mr = bx.mid.right
    edge(c) = [collect(unstyled(f[y]))[c] for y in L.my:(L.my + L.mh - 1)]
    inlist = L.ly + L.lh - L.my                   # rows of it beside the list
    @test all(in((mr, W.TermIFrame.thumbglyph(mr))), edge(L.lw)[1:inlist-1])
    @test edge(L.lw)[inlist] == bx.bottom.right
    @test edge(L.lw - 1)[1] == bx.top.right
    @test all(==(mr), edge(L.lw - 1)[2:inlist])
    @test edge(L.lw - 1)[inlist + 1] == bx.bottom.left
    @test edge(L.lw)[inlist + 1] == bx.top.right
    @test all(==(mr), edge(L.lw)[inlist+2:end-1])
    @test W.hitpane(L, L.lw, L.my + 1) === nothing   # the list's border, not a row
    # Off it, the pane goes back to its slot and the list is where it was.
    top = st.top
    st.sel = short; frame(st, w, h)
    @test W.layout(st, w, h).lh == L.lh && W.layout(st, w, h).lvh == L.lh - 2
    @test st.top == top
    # A new size forgets the hold: the lines wrap to the width, the bound is
    # the height.
    frame(st, w, h + 1)
    @test st.metahold == lens[short]
end
