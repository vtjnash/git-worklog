# The composer, as this program wraps it.
#
# The buffer, the keys, the wrapping and the box are `TermInput.TextArea` and
# are tested in that package. What is asserted here is the three things the
# wrapper adds: escape asks before throwing words away, `^s` submits to the
# callback that opened it, and `^r` drops in the block the caller handed over.

@testset "the composer" begin
    ctrl = W.Controller()
    got = Ref("")
    v = W.EditorView("comment", "on managers.jl:544", t -> got[] = t)
    type!(s) = for c in s; W.handle!(v, W.keycode(c), ctrl); end

    type!("hello")
    W.handle!(v, 13, ctrl)                       # enter splits at the cursor
    type!("world")
    @test W.text(v) == "hello\nworld"

    # ^s submits and pops, and what the callback gets is stripped.
    W.handle!(v, 13, ctrl)
    @test W.handle!(v, 19, ctrl) === :pop
    @test got[] == "hello\nworld"

    # Esc asks first. What is in this buffer is the one thing in the program
    # that is nowhere else - a note is on disk as it is typed, a draft review is
    # on GitHub - so the key that throws it away is the one key here that
    # confirms.
    sent = Ref("")
    w = W.EditorView("Comment on r#1", "", t -> sent[] = t)
    W.push_view!(ctrl, w)
    # Nothing written is nothing to lose, and asking would put a dialog in front
    # of every composer opened by mistake.
    @test W.handle!(w, 27, ctrl) === :pop
    @test length(ctrl.stack) == 1                # no question, just the editor
    for c in "half a comment"; W.handle!(w, W.keycode(c), ctrl); end
    @test W.handle!(w, 27, ctrl) === :ok         # the editor stays put
    q = last(ctrl.stack)
    @test q isa W.ConfirmView && occursin("Discard", q.title)
    @test any(n -> occursin("Comment on r#1", n), split(q.note, '\n'))
    # Any other key goes back to writing, with every character still there.
    @test W.handle!(q, Int('n'), ctrl) === :pop
    pop!(ctrl.stack)
    @test W.text(w) == "half a comment" && w in ctrl.stack
    # `y` is what discards, and it takes the editor with it rather than itself:
    # the answer runs while the question is still the view on top.
    @test W.handle!(w, 27, ctrl) === :ok
    @test W.handle!(last(ctrl.stack), Int('y'), ctrl) === :pop
    pop!(ctrl.stack)
    @test !(w in ctrl.stack) && sent[] == ""     # and nothing was submitted
    empty!(ctrl.stack)

    # `^r` is the caller's key, not the composer's: `TextArea` hands it back
    # unhandled and this is what binds it. The block goes in whole under an
    # empty buffer, and the footer says so.
    s = W.EditorView("t", "", identity; suggest = "```suggestion\nfixed = 1\n```")
    @test W.handle!(s, W.C_R, ctrl) === :ok
    @test W.text(s) == "```suggestion\nfixed = 1\n```\n"
    @test occursin("suggestion inserted", s.status)
    # And where there is nothing to suggest, the footer says that instead of
    # the key doing nothing at all.
    n = W.EditorView("t", "", identity)
    W.handle!(n, W.C_R, ctrl)
    @test occursin("nothing to suggest", n.status) && isempty(W.text(n))
    # The next keystroke clears it, so a message never outlives what it was
    # about.
    W.handle!(n, W.keycode('x'), ctrl)
    @test isempty(n.status)

    # An empty buffer will not submit unless the caller said it may - an
    # approval needs no words, a comment does.
    e = W.EditorView("t", "", t -> got[] = "should not run")
    @test W.handle!(e, 19, ctrl) === :ok && occursin("nothing to send", e.status)
    ok = Ref("")
    a = W.EditorView("t", "", t -> ok[] = "ran"; allow_empty = true)
    @test W.handle!(a, 19, ctrl) === :pop && ok[] == "ran"

    # Whatever the state, the frame is the size it was asked for.
    v2 = W.EditorView("t", "", identity; initial = "0123456789abcdefghij")
    for (w, h) in ((80, 24), (120, 40), (60, 12))
        ls = split(frame(v2, w, h), "\n")
        @test length(ls) == h && all(width(l) == w for l in ls)
    end

    # suspend runs the body and puts the screen back. The sequences are
    # `TermInput`'s; what is asserted here is that the controller's terminal and
    # its mouse are what get handed over, and written where it writes.
    ran = Ref(false)
    buf = IOBuffer()
    held = W.Controller(W.enter_terminal(IOBuffer(), buf; altscreen = true, mouse = true))
    take!(buf)
    W.suspend(() -> ran[] = true, held)
    out = String(take!(buf))
    @test ran[]
    @test occursin("\e[?1049l", out) && occursin("\e[?1049h", out)
    @test occursin(W.mouse_reporting(false), out) && endswith(out, W.scheme_reports(true))
end

@testset "a send that fails keeps the words" begin
    # The composer used to pop on `^s` whatever the answer, and a failed post
    # left one line on the browser's status row - gone at the next key - and
    # the comment gone with the composer. An `Unsent` now stays on the
    # composer's own row with the text under it; anything else the callback
    # answers - a status string, nothing - is a send, and pops as before.
    ctrl = W.Controller()
    answer = Ref{Any}(W.Unsent("HTTP 502 from GitHub"))
    sent = String[]
    ev = W.EditorView("Comment", "", b -> (push!(sent, b); answer[]); initial = "a remark")
    W.push_view!(ctrl, ev)
    @test W.handle!(ev, W.C_S, ctrl) === :ok
    @test sent == ["a remark"]
    @test W.text(ev) == "a remark"
    @test occursin("HTTP 502", ev.status) && occursin("tries again", ev.status)
    answer[] = "posted"
    @test W.handle!(ev, W.C_S, ctrl) === :pop
    @test length(sent) == 2
    answer[] = nothing
    @test W.handle!(ev, W.C_S, ctrl) === :pop
end

@testset "^c copies the words out" begin
    # The text as written, whole, by OSC 52 - the one copy that works through
    # tmux and ssh - with the footer saying how much went, since a terminal
    # that has OSC 52 off drops it without a word. An empty composer says so
    # instead of copying nothing.
    out = IOBuffer()
    ctrl = W.Controller(W.HeldTerminal(IOBuffer(), out))
    ev = W.EditorView("Comment", "", identity)
    @test W.handle!(ev, W.C_C, ctrl) === :ok
    @test ev.status == "nothing to copy" && position(out) == 0
    for c in "two\nlines"; W.handle!(ev, c == '\n' ? 13 : W.keycode(c), ctrl); end
    @test W.handle!(ev, W.C_C, ctrl) === :ok
    @test ev.status == "copied 2 lines"
    @test String(take!(out)) == string("\e]52;c;", W.Base64.base64encode("two\nlines"), "\a")
    @test occursin("^c copies", ev.hint)
end

@testset "the merge composer names the file it hands to \$EDITOR" begin
    # A merge message is a git commit message, and an editor knows that only
    # from the file's name - vim picks `gitcommit` by basename and nothing
    # else - so the merge composer alone names its file `MERGE_MSG`. A
    # comment is text of no particular kind and keeps the `TextArea` default,
    # a name with no suffix to claim one.
    st = mkstate()
    ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
    it = st.items[st.sel]
    ms = W.Events.merge_info(id = "x", oid = "o", state = "OPEN", mergeable = "MERGEABLE",
                             status = "CLEAN", base = "master", commits = 1,
                             methods = ["SQUASH"])
    W.merge_compose(st, ctrl, it, ms, "SQUASH")
    top = ctrl.stack[end]
    ev = top isa W.SideView ? top.inner : top
    @test ev isa W.EditorView && ev.filename == "MERGE_MSG"
    @test W.EditorView("Comment on r#1", "", identity).filename == "message"
end

@testset "a composer marks the words its lists do not have" begin
    # The marking is TermInput's (`misspelt`); what is this program's is which
    # words are known - the lists `[spelling]` names, your own, and the people
    # the list knows - and that nothing is marked before a list is read.
    @test W.read_words("Licence text\nmore of it\n---\nA\nAA's\ncolor\n\n") ==
          Set(["A", "AA's", "color"])
    @test W.read_words("cat\ndog/S\n") == Set(["cat", "dog"])
    # A name is the artifact's list, where `Pkg.instantiate` put it; a path
    # is a file.
    p = W.wordspath("en_US")
    @test p === nothing || endswith(p, "en_US.txt")
    @test W.wordspath("~/w.txt") == expanduser("~/w.txt")

    d = mktempdir()
    keep = W.USER_CONFIG[]
    list = joinpath(d, "words.txt")
    write(list, "licence\n---\nthe\ncat\nsat\non\nmat\n")
    base = read(keep, String)
    spelling(lists, words) = write(W.USER_CONFIG[], string(base, "\n[spelling]\nlists = ",
                                                        repr(lists), "\nwords = ", repr(words), "\n"))
    try
        W.USER_CONFIG[] = joinpath(d, "config.toml")
        st = mkstate()
        ctrl = W.Controller(); ctrl.running = true; push!(ctrl.stack, st)
        it = st.items[st.sel]
        # A list that cannot be read is no list, and with no list nothing is
        # known - so nothing is marked, rather than everything.
        spelling([joinpath(d, "none.txt")], ["zork"])
        @test isempty(W.spelling_words(st, it))
        spelling([joinpath(d, "none.txt"), list], ["zork"])
        sets = W.spelling_words(st, it)
        @test length(sets) == 3 && "mat" in sets[1] && !("licence" in sets[1]) &&
              sets[2] == Set(["zork"])
        @test W.login() in sets[3] && lowercase(it.author) in sets[3]
        # A url not downloaded yet is no list; once it is, it is read, and
        # nothing is asked of the network for it again.
        url = "https://example.invalid/words.txt"
        spelling([url], ["zork"])
        @test isempty(W.spelling_words(st, it))
        mkpath(dirname(W.wordsfile(url)))
        write(W.wordsfile(url), "licence\n---\nteh\n")
        @test "teh" in first(W.spelling_words(st, it))
        @test W.fetch_wordlists!() == 0
        empty!(W.WORDLISTS)
        spelling([list], ["zork"])

        # The comment composer is handed them, and draws what none of them
        # has in the theme's `misspelt` - and not what is in a code span.
        W.compose_action(st, ctrl, it, 80)
        top = ctrl.stack[end]
        ev = top isa W.SideView ? top.inner : top
        @test ev isa W.EditorView && !isempty(ev.ta.words)
        for c in "the cat zork sat on teh mat `qqq` "; W.handle!(ev, W.keycode(c), ctrl); end
        marks = [r.string[a.region] for r in W.render(ev, 80, 20)
                 for a in Base.annotations(r) if a.value == W.THEME.misspelt]
        @test marks == ["teh"]
    finally
        W.USER_CONFIG[] = keep
        empty!(W.WORDLISTS)
    end
end
