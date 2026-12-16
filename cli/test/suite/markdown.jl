# A comment's markdown, drawn as GitHub draws it. Every one of these was a real
# comment that came out mangled - most of them by Term, which drew markdown
# until TermInput did - and the assertions are about what GitHub shows, so
# they hold whatever draws it.

@testset "fenced code blocks are lifted out into nodes of their own" begin
    segs = W.split_fences("before\n\n```julia\nf(x)\n  g\n```\n\nafter")
    @test [(k, sm) for (k, sm, _) in segs] == [(:text, ""), (:code, "julia"), (:text, "")]
    @test segs[2][3] == "f(x)\n  g"
    @test W.split_fences("no code here") == [(:text, "", "no code here")]
    # An unclosed fence gives its lines back rather than swallowing them.
    @test occursin("dangling", W.split_fences("a\n```\ndangling")[1][3])
    @test W.split_fences("~~~\nx\n~~~")[1][1] === :code

    ns = W.body_nodes("alice", "before\n\n```julia\nf(x)\n```\n\nafter", "http://x", true)
    code = [n for n in ns if n.kind === :plain]
    @test length(code) == 1
    @test code[1].depth == 1 && occursin("julia", code[1].header)
    @test code[1].open                                  # short blocks stay open
    long = W.body_nodes("a", string("```\n", join(["l$i" for i in 1:40], "\n"), "\n```"),
                        "", true)
    @test !first(n for n in long if n.kind === :plain).open   # long ones fold away

    # No box, and nothing wider than the pane - the whole point.
    wide = W.body_nodes("a", string("```\n", "x"^250, "\n```"), "", true)
    for n in wide; n.kind === :plain && (n.open = true); end
    rs = W.rows(wide, 96)
    @test all(width(r.text) <= 96 for r in rs)
    @test !any(occursin("│", unstyled(r.text)) || occursin("└", unstyled(r.text)) for r in rs)

    # A lifted block is drawn in its language's colours where it has a
    # highlighter, as the same block inside markdown is; a copy is the code.
    W.load_theme!(THEME_DEFAULT)
    ns = W.body_nodes("a", "```julia\nfunction f(x)\n\treturn x\nend\n```", "", true)
    c = only(n for n in ns if n.kind === :plain)
    @test c.meta["lang"] == "julia"
    ls = W.nodelines(c, 60)
    @test [rstrip(unstyled(l)) for l in ls] == ["function f(x)", "        return x", "end"]
    @test [sr for (_, sr) in c.srcs] == ["function f(x)", "\treturn x", "end"]
    if VERSION >= v"1.12"
        @test occursin(faceesc(W.MD_STYLE[].faces[:keyword])[1] * "function", ansi(ls[1]))
    end
    # A language nothing highlights is drawn as it was.
    ns = W.body_nodes("a", "```python\ndef f(): pass\n```", "", true)
    @test W.nodelines(only(n for n in ns if n.kind === :plain), 60) == ["def f(): pass"]

    # A plain node must not double its braces: it is not markdown at all.
    n = W.Node("h", "f() { Dict{String,Int}() }", :plain, true)
    @test unstyled(join(W.nodelines(n, 80), "")) == "f() { Dict{String,Int}() }"
end

@testset "inline code is a background, not a shout" begin
    lines(t, w) = ansi.(W.nodelines(W.Node("h", t, :md, true), w))
    plain(t, w) = strip(join([unstyled(l) for l in lines(t, w)], " "))

    bg_on, bg_off = faceesc(W.MD_STYLE[].code)
    ls = lines("call `Sockets.bind` and `false` here", 70)
    @test count(l -> occursin(bg_on, l), ls) >= 1
    @test sum(count(bg_on, l) for l in ls) == 2          # one per span
    # The backticks stay, so a copy keeps the formatting the author wrote.
    @test plain("call `Sockets.bind` and `false` here", 70) ==
          "call `Sockets.bind` and `false` here"
    # Nothing is left in force at the end of a row, at any width: a span the
    # wrap split is closed on one row and opened again on the next.
    for w in (24, 40, 70, 120)
        for t in ("call `Sockets.bind` here",
                  "a `span with several words that will not fit on one line at all` yes",
                  "unclosed `backtick here", "no code at all here")
            @test all(l -> count(bg_on, l) == count(bg_off, l),
                      lines(t, w))
        end
    end
    @test occursin("`span with several words", plain("a `span with several words that will not fit on one line at all` yes", 30))
    # And the background never reaches the plain text.
    @test !occursin("[48;5;238m", plain("call `x` here", 70))

    # A span the wrap split carries its background onto the next row, and the
    # spans after it on that row stay right side out. When a span was found by
    # its delimiters after Term wrapped it, the closing one of `ErrorEx|ception`
    # opened a span and the prose up to the next was drawn on the background
    # (julia#63360).
    function shaded(ls)             # (text on the background, text off it)
        on, off, bg = IOBuffer(), IOBuffer(), false
        for l in ls, m in eachmatch(r"(\e\[[0-9;]*m)|([^\e]+)", l)
            if m[1] !== nothing
                m[1] == bg_on && (bg = true)
                m[1] in (bg_off, "\e[0m") && (bg = false)
            else
                write(bg ? on : off, m[2])
            end
        end
        String(take!(on)), String(take!(off))
    end
    para = "An invalid memory ordering passed to an atomic intrinsic throws " *
           "`ConcurrencyViolationError`, but `intrinsic_exct` had no case for " *
           "`atomic_fence` or the `atomic_pointer*` intrinsics. They fell through " *
           "to the checks for math intrinsics, which reject the `Symbol` ordering " *
           "argument with `ErrorException`, so inference concluded that only " *
           "`ErrorException` could be thrown."
    spans = join(m.match for m in eachmatch(r"`[^`]*`", para))
    for w in 24:4:140
        on, off = shaded(lines(para, w))
        @test replace(on, r"\s" => "") == replace(spans, r"\s" => "")
        @test !occursin('`', off)
    end
    # Some width in that range does split a span, or the loop proved nothing.
    @test any(w -> any(l -> isodd(count('`', unstyled(l))), lines(para, w)), 24:4:140)
    # A backtick left open is text, and does not reach across a paragraph.
    on, off = shaded(lines("a `b\n\nc `d` e", 80))
    @test on == "`d`" && occursin("a `b", off)
end

@testset "markup does not eat the text" begin
    render(t) = strip(unstyled(join(W.nodelines(W.Node("h", t, :md, true), 100), " ")))
    # Julia's Markdown opens emphasis on an intraword underscore and it takes
    # two to pair, so a single identifier was never the failing case.
    @test render("call deliver_result and connect_to_peer here") ==
          "call deliver_result and connect_to_peer here"
    @test render("snake_case_name alone") == "snake_case_name alone"
    @test render("one_two three_four") == "one_two three_four"
    # Real emphasis - an underscore with a space before it - still works.
    @test render("a _real emphasis_ here") == "a real emphasis here"
    # Code is left alone: a backslash inside a span would print.
    @test render("`deliver_result` in code stays") == "`deliver_result` in code stays"
    @test render("mixed `a_b` and c_d_e here") == "mixed `a_b` and c_d_e here"

    # Escaped only where the parser in hand would make emphasis of it; the
    # renders above hold either way.
    esc = W.escape_source
    u = W.INWORD_EMPHASIS ? "\\_" : "_"
    @test esc("a_b") == "a$(u)b"
    @test esc("_leading and trailing_") == "_leading and trailing_"
    @test esc("```\nkeep_me\n```") == "```\nkeep_me\n```"          # fenced
    @test esc("    keep_me indented") == "    keep_me indented"    # indented
    @test esc("`keep_me` but not_this") == "`keep_me` but not$(u)this"
    @test esc("") == ""

    # Braces written as prose survive too. Term's markup was `{...}`, and it
    # deleted anything shaped like a tag, then doubled what it escaped; the
    # braces are text to the renderer now, and `escape_source` leaves them be.
    @test render("a Tuple{Type{S{N}}} sig") == "a Tuple{Type{S{N}}} sig"
    @test render("mixed Set{Int} and `Vector{T}` here") == "mixed Set{Int} and `Vector{T}` here"
    @test render("a { lone brace") == "a { lone brace"
    @test esc("a {b}") == "a {b}"
    @test startswith(render("**bold {x}** _it {y}_ [link {l}](http://x)"), "bold {x} it {y} link {l} ")
    # A code span in emphasis is a code span, not the `Markdown.Code(...)` Term
    # once printed it as (seen on julia#62889).
    @test render("**Why `JL_GC_PUSHARGS` frames are the hard case.**") ==
          "Why `JL_GC_PUSHARGS` frames are the hard case."
    @test render("_a `b` c_") == "a `b` c"
    # And `wl show`, which is the same rows without the pane.
    @test unstyled(only(W.render_md("a Dict{String,Int} and `T{S}`", 80; pad = false)).text) ==
          "a Dict{String,Int} and `T{S}`"
    @test esc("`keep {this}`") == "`keep {this}`"        # code is left alone

    # GitHub's shortcodes are the characters it draws for them - not in code,
    # not after a letter, not a name it does not know - and without the
    # presentation selector, whose second column `textwidth` does not count.
    @test render("thanks :tada: from :robot: :+1:") == "thanks 🎉 from 🤖 👍"
    @test render("`:robot:` stays") == "`:robot:` stays"
    @test esc("```\n:robot:\n```") == "```\n:robot:\n```"
    @test esc("at 12:30:45 or a:tada: or :nosuchname:") == "at 12:30:45 or a:tada: or :nosuchname:"
    @test esc(":white_check_mark: done") == "✅ done"               # the underscores are the name's
    @test esc(":warning:") == "⚠" && !occursin('\ufe0f', esc(":hash:"))
    @test W.EMOJI["robot"] == "🤖"

    # And the name is findable, which is the point.
    st = mkstate()
    st.nodes = [W.Node("h", "guard the raw stderr writes in deliver_result and connect_to_peer",
                       :md, true)]
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    st.focus = :detail
    st.search = "deliver_result"
    @test length(W.match_rows(st, 100)) == 1
end

@testset "a match cut by the wrap is marked on both rows" begin
    ENV["COLUMNS"], ENV["LINES"] = "150", "40"
    # The highlight made visible: `<` and `>` round what is in `match_bg`.
    function seen(r)
        t = String(r)
        io, i = IOBuffer(), 1
        for m in sort([a.region for a in Base.annotations(r) if a.value == W.THEME.match_bg];
                      by = first)
            write(io, SubString(t, i, prevind(t, first(m))), "<", over(r, m), ">")
            i = last(m) + 1
        end
        write(io, SubString(t, i))
        String(take!(io))
    end
    detail(st) = [l for l in seen.(W.render(st, 150, 40)) if occursin("<", l)]

    st = mkstate()
    # Long enough to wrap in a 96-column pane, with the query spanning the break.
    st.nodes = [W.Node("a", "alpha beta gamma delta epsilon zeta eta theta iota kappa " *
                            "lambda mu nu xi omicron pi rho sigma tau upsilon phi chi", :md, true)]
    st.loaded = string(st.items[st.sel].url, ":", st.mode)
    st.focus = :detail; st.searchin = :detail
    iw = W.layout(st, 150, 40).riw
    body = [r for r in W.rows(st.nodes, iw) if !r.header]
    @test length(body) > 1                          # it really does wrap
    # The two words either side of the break.
    tail = split(unstyled(body[1].text))[end]
    head = split(unstyled(body[2].text))[1]
    st.search = string(tail, " ", head)
    @test !any(occursin(st.search, unstyled(r.text)) for r in W.rows(st.nodes, iw))
    marked = detail(st)
    @test length(marked) == 2                       # both halves marked
    joined = join(marked, "\n")
    @test occursin(string("<", tail, ">"), joined) && occursin(string("<", head, ">"), joined)

    # An ordinary match is marked once, exactly.
    st.search = "gamma"
    one = join(detail(st), "\n")
    @test occursin("<gamma>", one) && count(==('<'), one) == 1

    # Nothing invented, and the pane's printable text is untouched.
    st.search = "zzzz"
    @test isempty(detail(st))
    st.search = "gamma"
    pane_of(f) = [String(first(l, 100)) for l in split(unstyled(f), "\n")[2:end-2]]
    lit = deepcopy(st); lit.search = ""
    @test pane_of(frame(st, 150, 40)) == pane_of(frame(lit, 150, 40))

    # Indented rows: the depth padding is not part of the source.
    st2 = mkstate()
    st2.nodes = [W.Node("top", "", :md, true),
                 W.Node("in", "alpha beta gamma delta epsilon", :md, true, 1)]
    st2.loaded = string(st2.items[st2.sel].url, ":", st2.mode)
    st2.focus = :detail; st2.searchin = :detail; st2.search = "gamma"
    @test occursin("<gamma>", join(detail(st2), "\n"))

    # row_span itself: a piece of the line, located with a moving cursor.
    r1 = W.Row(1, false, "alpha beta", "alpha beta gamma alpha beta", 0)
    @test W.row_span(r1, 0, 1) == 1:10
    @test W.row_span(r1, 0, 11) == 18:27            # the second copy, not the first
    @test W.row_span(W.Row(1, false, "nope", "alpha beta", 0), 0, 1) === nothing
    @test W.row_span(W.Row(1, false, "  beta  ", "alpha beta", 0), 2, 1) == 7:10
    # A tab in prose is drawn as a space, and the row is still a piece of its line.
    @test W.row_span(W.Row(1, false, "a b c", "a\tb\tc", 0), 0, 1) == 1:5
end

@testset "tab-separated columns under a quote stay in the pane, and in the quote" begin
    # julia#64488: a table pasted as tab-separated text under a quoted line.
    # Each tab was measured as no columns and drawn to the terminal's next
    # stop, so every row of the table tore the pane's edge; and the quote
    # ended at the table, which GitHub draws inside it.
    body = "> Here they are:\nfunction\tx (Float16)\tgot\nsin\t-300.0\t1.0\n\n> after\nplain"
    rs = W.render_md(body, 40)
    @test all(r -> width(r.text) == 40 && !occursin('\t', String(r.text)), rs)
    @test [rstrip(unstyled(r.text)) for r in rs] ==
          ["│ Here they are:", "│ function x (Float16) got", "│ sin -300.0 1.0", "",
           "│ after", "│ plain"]
    @test occursin("function\tx (Float16)\tgot", rs[2].src)   # a copy keeps the tabs

    esc = W.escape_source
    @test esc("> a\nb\nc") == "> a\n> b\n> c"
    @test esc("> > a\nb") == "> > a\n> > b"
    @test esc(">a\n    b") == ">a\n> b"                      # not code: a paragraph goes on
    @test esc("> - item\nmore") == "> - item\n> more"
    # A line that could start a block ends the quote, as it did before.
    for b in ("> a\n\nb", "> a\n- b", "> a\n1. b", "> a\n# b", "> a\n---", "> a\n```\nb\n```",
              "> a\n<div>", "> ---\nb", "> # h\nb", ">     code\nb", "> \nb")
        @test esc(b) == b
    end
    # Code in a quote is code: nothing in it is escaped.
    @test esc("> ```\n> a_b :tada:\n> ```") == "> ```\n> a_b :tada:\n> ```"
    @test esc(">     a_b") == ">     a_b"

    # The escape is meant for the inline parser, and HTML never reaches it:
    # a nanosoldier report's image keeps its url whole, block or inline.
    img = "<img src=https://x/by_hash/50ce470_vs_5d5a176/summary.png>"
    for b in (img, "text\n" * img, "<div>\na_b__c\n</div>")
        @test !any(r -> occursin('\\', String(r.text)) || occursin('\\', r.src),
                   W.render_md(b, 200))
    end
    @test occursin("50ce470_vs_5d5a176", W.render_md(img, 200)[1].src)
    @test occursin("a_b__c", join((r.src for r in W.render_md("<div>\na_b__c\n</div>", 80)), "\n"))
    # Prose beside it is still escaped, and still drawn as written.
    @test rstrip(unstyled(W.render_md("a <span>x</span> deliver_result and connect_to_peer", 80)[1].text)) ==
          "a <span>x</span> deliver_result and connect_to_peer"
end

@testset "span highlighting" begin
    red = W.Face(foreground = W.SimpleColor(:red))
    s = W.faced("red", red) * " and green"
    hl = W.hlspan(s, W.findhits(unstyled(s), "green"), W.THEME.match_bg)
    @test unstyled(hl) == unstyled(s)          # nothing printable is disturbed
    # Over the match and nothing else, and the colour before it is its own.
    @test faces(hl) == ["red" => red, "green" => W.THEME.match_bg]
    @test W.findhits("aXbXc", "x") == [2:2, 4:4]
    @test isempty(W.findhits("abc", ""))
    @test W.hlspan("plain", UnitRange{Int}[], W.THEME.match_bg) == "plain"
    # A match inside styled text keeps the style around it.
    green = W.Face(foreground = W.SimpleColor(:green))
    s2 = W.faced("foo bar baz", green)
    @test faces(W.hlspan(s2, W.findhits(unstyled(s2), "bar"), W.THEME.match_bg)) ==
          ["foo bar baz" => green, "bar" => W.THEME.match_bg]
end

@testset "a comment is drawn as GitHub draws a comment" begin
    lines(t, w = 80) = [rstrip(unstyled(l)) for l in W.nodelines(W.Node("h", t, :md, true), w)]
    # A newline is a line break, which is what GitHub's own renderer makes of
    # it in a comment (`<br>`); read as a space, a comment wrapped by hand is
    # reflowed.
    @test filter(!isempty, lines("the quick brown fox\njumps over\nthe **lazy\ndog**")) ==
          ["the quick brown fox", "jumps over", "the lazy", "dog"]
    # A blank line is still a paragraph, and a long line still wraps.
    @test count(isempty, lines("one\n\ntwo")) >= 1
    @test length(filter(!isempty, lines("word "^30, 40))) > 1

    # A column with no colon is drawn left, as GitHub draws it; the stdlib
    # reads it as `:r`. One with colons keeps what they say.
    t = W.parse_gfm("| a | b | c | d |\n|---|:--|--:|:-:|\n| 1 | 2 | 3 | 4 |").content[1]
    @test t.align == [:l, :l, :r, :c]
    @test W.parse_gfm("a | b\n--- | ---:\n1 | 2").content[1].align == [:l, :r]
    # Anything else parses as it did.
    @test W.parse_gfm("# h\n\n- a\n- b").content[2] isa W.Markdown.List
    @test W.parse_gfm("not | a table").content[1] isa W.Markdown.Paragraph
    rows = lines("| Advisory | CVSS |\n|---|---|\n| JLSEC-2026-1275 | 9.4 |")
    head = only(filter(l -> occursin("Advisory", l), rows))
    @test occursin(r"│ Advisory +│", head)                      # left, not right

    # An empty list item keeps its bullet, and a code span in a table's header
    # stays one row - both were Term's to get wrong once.
    @test count(l -> occursin("•", l), lines("- a\n-\n- b")) == 3
    rows = filter(l -> occursin("│", l), lines("| `code` | b |\n|---|---|\n| 1 | 2 |"))
    @test length(rows) == 2 && occursin("`code`", rows[1])
    # And a table in a list is a box at the list's indent, not one centred
    # beside the bullet.
    @test lines("- item\n\n  | a | b |\n  |---|---|\n  | 1 | 2 |")[3:4] ==
          ["  ╭───┬───╮", "  │ a │ b │"]
end

@testset "what Term could not draw" begin
    lines(t, w = 60) = [rstrip(unstyled(l)) for l in W.nodelines(W.Node("h", t, :md, true), w)]
    # A table wider than the pane is fitted to it, its widest column narrowed
    # and its cells wrapped rather than cut; Term drew every column at its
    # widest cell and let the pane's wrapping break the box (FedeClaudi/Term.jl#314).
    wide = "| key | value |\n|---|---|\n| a | " * "several words "^8 * "|\n| b | c |"
    n = W.Node("h", wide, :md, true)
    ls = W.nodelines(n, 40)
    @test all(l -> width(l) == 40, ls)
    @test count(l -> occursin("several", l), ls) > 1
    @test startswith(unstyled(ls[1]), "╭") && startswith(unstyled(ls[end]), "╰")
    # A copy of a wrapped list item is the item as written, marker and all.
    n = W.Node("h", "- " * "an item long enough to be wrapped "^3, :md, true)
    W.nodelines(n, 40)
    @test length(n.srcs) > 1 && allequal(sr for (_, sr) in n.srcs)
    @test [p for (p, _) in n.srcs] == [0; ones(Int, length(n.srcs) - 1)]
    @test startswith(n.srcs[1][2], "• an item") && startswith(n.srcs[1][3], "- an item")
    # A code block inside a list is drawn at the item's indent, its background
    # padded to the pane, rather than as a panel beside the bullet.
    W.load_theme!(THEME_DEFAULT)
    ls = W.nodelines(W.Node("h", "- item\n\n  ```\n  x = 1\n  ```", :md, true), 40)
    code = only(filter(l -> occursin("x = 1", unstyled(l)), ls))
    @test startswith(unstyled(code), "     x = 1")
    @test faceon(W.MD_STYLE[].codeblock, code) && width(code) == 40
    # A heading with a code span in it is one row; Term drew `## a `b` c` as
    # three centred lines (FedeClaudi/Term.jl#313).
    @test filter(!isempty, lines("## a `b` c")) == ["a `b` c"]
    # A quote keeps its bar on every row it wraps to.
    @test all(l -> startswith(l, "│"), lines("> " * "quoted words "^10, 40))
end

@testset "a copy is the markdown it was written as" begin
    ns = W.body_nodes!(W.Node[], "h", "Some **bold** text:\n\n```julia\nf(x) = 1\n```\n\n- a `b`\n- c\n\n> quoted", "", true)
    rs = W.rows(ns, 80)
    body = [r for r in rs if !(r.header && r.node == 1)]
    copy(rs) = W.TermInput.copytext(W.copylines(ns, rs))
    # Across the lifted block: its fences come back in place of its header.
    @test copy(body) == "Some **bold** text:\n```julia\nf(x) = 1\n```\n- a `b`\n- c\n\n> quoted"
    # All inside it: the code alone.
    code = [r for r in rs if !isempty(r.fence)]
    @test !isempty(code) && copy(code) == "f(x) = 1"
    hdr = findfirst(r -> r.header && haskey(ns[r.node].meta, "lang"), rs)
    @test copy(rs[hdr:hdr+1]) == "f(x) = 1"
    # The rows a search or a click reads are still what is drawn.
    @test any(r -> r.src == "• a `b`" && r.written == "- a `b`", rs)
    # The header's copy mark takes the comment and what is nested in it.
    @test W.node_text(ns, 1, 80) == "Some **bold** text:\n\n```julia\nf(x) = 1\n```\n\n- a `b`\n- c\n\n> quoted"
    @test W.node_text(ns, 2, 80) == "f(x) = 1"
end
