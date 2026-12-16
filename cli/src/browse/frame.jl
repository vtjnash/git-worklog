# The frame: the detail pane on its own - it is also drawn beside a hosted
# child - and then the whole screen, which is `render` and is pure.

"""Whether a pane that runs past its box draws its scroll bar's thumb over its
right border: `scrollbar` in `config.toml`, read at startup."""
const SCROLLBAR = Ref(true)

"""The thumb over a pane's right border, as `bordered` takes it: for a window of
`n` rows starting at row `top` of `total`, or none when the scroll bar is off.
"""
panethumb(top::Int, n::Int, total::Int) =
    SCROLLBAR[] ? scrollthumb(top, n, total, n) : 1:0

"""The detail pane: the item's title, then whatever `st.mode` selected —
the thread, the diff or the checks — wrapped to `w` and scrolled to `st.nrow`.

Split out of `render_frame` so it can also be drawn on its own, beside a pane
hosting a child program. There it is the whole left column rather than one of
three stacked ones, which is the difference between four rows of a thread and
twenty while a build runs next to it.

It mutates `st`: `hdr` for the mouse, and the scroll offset it settles on. That
is how it already worked as part of `render_frame`, and both callers want the
same thing remembered.
"""
function detail_pane(st::BState, it::Union{Nothing,Item}, rw::Int, rh::Int, focused::Bool,
                     at::DateTime = utcnow())
    riw = rw - 4
    # What the keys have to measure against, recorded for the same reason `hdr`
    # is: only the thing that draws it knows how wide it got. `render_frame`
    # hands over what `layout` said, but a hosted pane hands over half the
    # screen - and a row index taken against the other number lands on a line
    # that was wrapped somewhere else. And the indices already taken - the
    # cursor, and the rows a drag went over - are carried across to the new
    # wrapping before the width is forgotten, or they would land there too.
    rewrap!(st, st.diw, riw)
    st.diw, st.dpage = riw, max(1, rh - 3)
    # The item title again, above the detail. The title bar is a row away at the
    # top of the screen and easy to lose track of once you have scrolled into a
    # long thread.
    rrows = Row[]
    if it !== nothing
        htitle = osc8(weblink(it), faced(it.ref, THEME.bold)) * "  " * kind_phrase(it) *
                 "  " * osc8(weblink(it), it.title)
        for l in rowwrap(htitle, riw)
            push!(rrows, Row(0, false, l, string(it.ref, "  ", it.title), 0))
        end
        push!(rrows, Row(0, false, faced("─"^riw, THEME.dim), "", 0))
    end
    # The mouse turns a screen row into an `nrow` by subtracting this, and only
    # here is it known - the item title wraps to however many rows it wraps to.
    st.hdr = length(rrows)
    # With the copy marks: this is the one place the pane is actually drawn,
    # and the mark is an offer to click that only holds while we own the mouse.
    # And with the clock, for the same reason: how long ago a comment was made
    # is drawn against `at` here and stored nowhere.
    nrows = rows(st.nodes, riw, st.mouse; at = at)
    append!(rrows, nrows)
    st.nrow = clamp(st.nrow, 1, max(1, length(nrows)))
    sr = selrange(st)
    if !isempty(st.search) && st.searchin === :detail
        # Marked against the source rather than against the row, so that a match
        # the wrapping cut in half is marked on both of the rows it landed on.
        # Hits are found once per logical line; several rows share one.
        srchits = Dict{String,Vector{UnitRange{Int}}}()
        re = searchre(st.search)
        cursor = 1
        for i in 1:length(nrows)
            r = rrows[i + st.hdr]
            r.part == 0 && (cursor = 1)
            ind = 2 * st.nodes[r.node].depth
            sp = r.header ? nothing : row_span(r, ind, cursor)
            hs = if sp === nothing
                findhits(String(r.text), re)
            else
                cursor = last(sp) + 1
                out = UnitRange{Int}[]
                for mr in get!(() -> findhits(r.src, re), srchits, r.src)
                    lo, hi = max(first(mr), first(sp)), min(last(mr), last(sp))
                    lo <= hi &&
                        push!(out, (lo - first(sp) + 1 + ind):(hi - first(sp) + 1 + ind))
                end
                out
            end
            isempty(hs) && continue
            rrows[i + st.hdr] = Row(r.node, r.header, hlspan(r.text, hs, THEME.match_bg),
                                    r.src, r.part, r.gutter, r.written, r.fence)
        end
    end
    for i in 1:length(nrows)
        insel = sr !== nothing && sr[1] <= i <= sr[2]
        # Mark the cursor row so it is visible while paging through a body,
        # not only when it lands on a header. The selection outranks it.
        cur = st.focus === :detail && i == st.nrow
        r = rrows[i + st.hdr]
        # Otherwise a header in the diff says what it heads by its background,
        # as GitHub's do. Laid here and not in `rows`, and only where the cursor
        # is not: a background inside the row would outlast the cursor's.
        bg = insel ? THEME.select_bg : cur ? THEME.cursor_active_bg : header_bg(st, r)
        bg == Face() && continue
        rrows[i + st.hdr] = Row(r.node, r.header, hlrow(rowpad(r.text, riw), bg),
                                r.src, r.part, r.gutter, r.written, r.fence)
    end
    rvis, st.ntop = window(rrows, st.nrow + st.hdr, st.ntop, rh - 2)
    # The hunk header pinned over the top row while the hunk is scrolled under
    # it, so the file and the range are never off the screen. The cursor on
    # that row would be under the pin, so the window is moved one up first
    # and the pin found again against the new top.
    st.stuck = stuck_header(st.nodes, rrows, st.ntop, st.hdr)
    if st.stuck > 0 && st.nrow + st.hdr == st.ntop
        rvis, st.ntop = window(rrows, st.nrow + st.hdr, st.ntop - 1, rh - 2)
        st.stuck = stuck_header(st.nodes, rrows, st.ntop, st.hdr)
    end
    if st.stuck > 0 && length(rvis) > 1
        rvis[1] = pin_row(st, rrows[st.stuck + st.hdr], riw)
    end

    total = length(nrows)
    rtitle = string(String(st.mode),
                    it === nothing ? "" : string("  ", it.ref),
                    total > 0 ? string("  ", st.ntop, "-",
                                       min(total, st.ntop + rh - 3), "/", total) : "") *
             (sr === nothing ? row("") :
                  "  " * faced(string(sr[2] - sr[1] + 1, " selected"), THEME.bold))

    box = bordered([r.text for r in rvis], rw, rh, rtitle; focused,
                   gutter = [r.gutter for r in rvis],
                   thumb = panethumb(st.ntop, rh - 2, length(rrows)))
    footer!(header!(box, size_label(diff_size(st.nodes))), pane_stamp(st, at))
end

"""How big the change the pane shows is, as `(added, removed)` lines, or
`nothing` where it shows none.

The hunks on screen, added up: the whole pull request under `d`, the commits
a second `d` picked, a push that only added under `p` - the size of what is
being read, from the text that is read. A thread has no hunks, and there it
is the whole pull request's as GitHub counts it, which the thread was read
with and carries on its first node. A range-diff has neither: its lines are
changes to a change, and a count of them is the size of nothing. By the nodes
and not by the mode, so nodes still up from the mode before are counted as
what they are.
"""
function diff_size(ns::Vector{Node})
    adds, dels, hunks = 0, 0, false
    for n in ns
        n.kind === :diff || continue
        v = get(n.meta, "lines", nothing)
        v isa Tuple{Int,Int} || continue
        adds += v[1]; dels += v[2]; hunks = true
    end
    hunks && return (adds, dels)
    isempty(ns) && return nothing
    v = get(ns[1].meta, "lines", nothing)
    v isa Tuple{Int,Int} ? v : nothing
end

"`diff_size` as the border says it: `+12 -3`, in the diff's own two colours."
size_label(::Nothing) = row("")
size_label(v::Tuple{Int,Int}) =
    faced(string("+", v[1]), THEME.diff_add) * " " * faced(string("-", v[2]), THEME.diff_del)

"""When what a pane shows was read, said on its bottom border: `loaded 14:02`,
`loading …` until it has been, and `· reloading …` while a re-read runs under
it. On the border because the border is there anyway - a row of its own would
make the pane a row taller or shorter as a load came and went - and not in the
status, which is what the keys say and was written over by every load one of
them started.

`at` is a unix time, 0 for nothing to say. The day is left out when it is today
where you are, which is the case a stamp is mostly read in.
"""
function load_stamp(at::Float64, now::DateTime; loading::Bool = false,
                    reloading::Bool = false, failed::Bool = false)
    loading && return "loading \u2026"
    at > 0 || return ""
    t = unix2datetime(at)
    day = local_str(t)
    when = first(day, 10) == first(local_str(now), 10) ? last(day, 5) : day
    string("loaded ", when, reloading ? " \u00b7 reloading \u2026" :
                            failed ? " \u00b7 re-read failed" : "")
end

"The detail pane's stamp: the thread, the diff or the checks, as `load_stamp`."
function pane_stamp(st::BState, at::DateTime)
    (st.sel == 0 || isempty(st.items)) && return ""
    key = mode_key(st, st.items[clamp(st.sel, 1, length(st.items))], st.mode)
    load_stamp(st.loaded == key ? st.loadedat : 0.0, at;
               loading = st.pendkey == key && !st.quiet,
               reloading = st.quiet && st.pendkey == key,
               failed = st.reloadfailed)
end

"The metadata pane's stamp, the same way."
function meta_stamp(st::BState, it::Union{Nothing,Item}, at::DateTime)
    it === nothing && return ""
    mine = st.metakey == it.url
    landed = mine && st.metaat > 0
    load_stamp(landed ? st.metaat : 0.0, at;
               loading = !landed && meta_waiting(st, it),
               reloading = landed &&
                           (st.metapending !== nothing || st.bundlepending !== nothing ||
                            # The merge's first answer is the row saying
                            # "loading…", not a re-read.
                            (st.mergepending !== nothing && st.merge !== nothing)))
end

"""Write `label` into the bottom border of a box `bordered` drew, at the right
end - the mirror of the title at the top left. The border's own face is lifted
off the row rather than asked for again, so it is whatever weight the box was
drawn in; a label that does not fit leaves the border as it was."""
function footer!(box::Vector{Styled}, label::AbstractString)
    (isempty(label) || isempty(box)) && return box
    l = box[end]
    cs = collect(String(l))
    lw = rowwidth(label)
    n = length(cs) - 5 - lw
    n >= 1 || return box
    # The face over the corner is the border's; the label is drawn dim in it.
    edge = Styled(string(cs[1], string(cs[2])^n, " "), Ann[])
    tail = Styled(string(" ", cs[2], cs[end]), Ann[])
    bf = Face[a.value for a in anns(l) if a.label === :face && 1 in a.region]
    f = isempty(bf) ? Face() : first(bf)
    box[end] = faced(edge, f) * faced(faced(label, THEME.dim), f) * faced(tail, f)
    box
end

"""Write `label` into the top border of a box `bordered` drew, at the right
end, over the bar the title leaves - `footer!` for the other border. It keeps
its own faces over the border's; a title that reaches that far leaves the
border as it was."""
function header!(box::Vector{Styled}, label::AbstractString)
    (isempty(label) || isempty(box)) && return box
    l = box[1]
    cs = collect(String(l))
    length(cs) >= 2 || return box
    # The bar is the run of the border's own character before the corner; a
    # space ends the title, so the run is never the title's.
    bar = 0
    while bar < length(cs) - 2 && cs[end - 1 - bar] == cs[2]
        bar += 1
    end
    # ` label ─╮` is written over it, and one of the bar is left before that.
    lw = rowwidth(label) + 4
    bar >= lw || return box
    bf = Face[a.value for a in anns(l) if a.label === :face && 1 in a.region]
    f = isempty(bf) ? Face() : first(bf)
    box[1] = rowhead(l, rowwidth(l) - lw) *
             faced(" " * label * string(" ", cs[2], cs[end]), f)
    box
end

"""What the number is of, said beside it: `issue`, `pull request`, `draft
pull request`, `branch` for an adopted one - the words the filter's kind axis
uses - with the state in front once it is over, `merged pull request`, `closed
issue` - and `notice` for a notice, whose ref already says its type.
`julia#62452` says neither, and which of the two it is decides what
the keys under it do: `d`, `p`, `M` and a review are a pull request's. Merged
is `merged` and closed is `closed`, the colours the state has everywhere else;
open is dim, being the usual case."""
function kind_phrase(it::Item)
    islocal(it) && return faced("branch", THEME.dim)
    isnotice(it) && return faced("notice", THEME.dim)
    what = it.is_pr ? (it.draft ? "draft pull request" : "pull request") : "issue"
    it.state == "MERGED" && return faced("merged " * what, THEME.merged)
    it.state == "CLOSED" && return faced("closed " * what, THEME.closed)
    faced(what, THEME.dim)
end

"""The mark in front of a list row, two columns wide: what it is, GitHub's
circle-dot for an issue and its fork for a pull request, in the row's own
colour; and a square in the colour the theme gives its state, `open`, `draft`,
`merged` or `closed`. An adopted branch and a notice have marks of their own,
so the refs stay in one column, and a notice has no state.

The colour is on a square because the fork is too thin to carry one: a state
could hardly be told from the next on it, and the circle, which is not, wanted
other shades of the same four. As a background behind them it was a stripe
down the list.

There is no pull request icon in Unicode; U+2443 is its nearest, a fork by
name. The issue's is U+2299 and not the filled U+25C9, whose ink was heavier
than the merge and comment marks'. A light row says no state, and is open."""
function kind_mark(it::Item)
    isnotice(it) && return faced("\u00b7", THEME.dim) * " "
    mark = islocal(it) ? "\u2387" : it.is_pr ? "\u2443" : "\u2299"
    mark * faced("\u25aa", it.state == "MERGED" ? THEME.merged :
                           it.state == "CLOSED" ? THEME.closed :
                           islocal(it) || it.draft ? THEME.draft : THEME.open)
end

"The title bar: the item under the cursor, by repository and number - the
form that reads on a tab and pastes into a search - or the bare name."
viewtitle(st::BState) =
    (st.sel == 0 || isempty(st.items)) ? "wl" :
    (it = st.items[clamp(st.sel, 1, length(st.items))];
     string("wl ", it.repo, isnotice(it) ? " " * notice_word(it.notice) :
                            it.number == 0 ? " " * it.branch : string("#", it.number)))

"""The title bar's right-hand end: when the corpus was last fetched -
`fetched_at`, GitHub's time, absolute and relative the way every other stamp
is drawn - or that `u`'s refresh is running. Empty when nothing has been
fetched, and for a corpus from before the refresh stamped it."""
function refresh_stamp(st::BState, at::DateTime)
    refreshing() && return faced("refreshing \u2026 ", THEME.dim)
    w = when_str(st.refreshed, at)
    isempty(w) ? row("") : faced("refreshed ", THEME.dim) * w * " "
end

"""Where the clock's rules go in a list ordered by one: `i => label` says a
rule reading `label` is drawn above item `i`.

The list is newest first under three of its four orders, and a row's place
in it says nothing readable about when: the stamp is on the metadata pane,
one row at a time. So a rule is drawn where the day changes - `today`,
`yesterday`, `3 days ago`, the calendar days of `day_label` - and one more,
`last refresh`, where the rows that moved since the corpus was last fetched
whole (`refreshed`, the title bar's stamp) end and the ones from before it
begin: the rows above it are the news the poll and the pane's own reads
brought in since `u`, and the rule is drawn only when there are some, since
a rule at the very top says nothing the stamp does not. Each row is dated
by the clock the order sorts on (`sortkey`), which is the only reading under
which the rules fall between the rows rather than among them. Nothing under
`:name`, which is not a clock.
"""
function list_rules(items::Vector{Item}, touched::Dict{String,String}, order::Symbol,
                    refreshed::AbstractString, at::DateTime)
    out = Pair{Int,String}[]
    order === :name && return out
    r = ts(refreshed)
    said = r === nothing
    prev = ""
    for (i, it) in enumerate(items)
        k = sortkey(it, touched, order)
        if !said
            t = ts(k)
            if t === nothing || t < r
                i > 1 && push!(out, i => "last refresh")
                said = true
            end
        end
        lab = day_label(k, at)
        isempty(lab) || lab == prev || push!(out, i => lab)
        prev = lab
    end
    out
end

"""The rule itself, exactly one row wide: `── yesterday ─────`."""
function rule_row(label::AbstractString, w::Int)
    s = string("\u2500\u2500 ", label, " ")
    faced(rowfit(s * "\u2500"^max(0, w - textwidth(s)), w), THEME.dim)
end

"""The browser's sign of life: the top-right corner of the pane that has the
keys, redrawn in the lit chrome on one tick and the quiet on the next. The
cursor is saved and put back round it (DECSC/DECRC), so a composer's caret
stays where the frame left it. Only the corner: the shape of the screen does
not change, and a reader who is not looking for it sees nothing.

The pane is the list's box or the detail's, by `focus`, at the geometry the
last frame was drawn at - `layout` over the same `nmeta` - which is the one
place the corner can be; a frame drawn since puts the corner back in the lit
chrome, which is the `on` state, and the next tick takes it from there. The
line goes with the bytes, since the frame after has to know to write it: it
writes only what changed, and the corner is not a change of the frame's.
"""
function pulse(st::BState, w::Int, h::Int, on::Bool)
    L = layout(st, w, h)
    row, col = st.focus === :detail ? (L.ry, L.rx + L.rw - 1) : (L.ly, L.lx + L.lw - 1)
    chrome = TermInput.CHROME[]
    cell = faced(string(TermInput.boxstyle().top.right), on ? chrome.strong : chrome.quiet)
    (row, string("\e7\e[", row, ";", col, "H", sprint(print, cell; context = :color => true), "\e8"))
end

"""The background a header row is drawn on, or the empty face.

In the diff, a hunk is blue and a hunk of a new file grey, which is how GitHub
marks where one region of a change ends and the next begins; a review comment
hanging off a line has its own. In the thread, a comment or a review is grey,
and blue when it is yours, as GitHub boxes them - and a push, a close or the
rule over what is new is none, being the timeline between the boxes rather
than one of them. Not the blank row above a top-level header, which is spacing.
"""
function header_bg(st::BState, r::Row)
    (r.header && !(r.part == 1 && isempty(r.text))) || return Face()
    n = st.nodes[r.node]
    n.kind === :diff && return get(n.meta, "newfile", false) === true ?
                               THEME.diff_file_bg : THEME.diff_hunk_bg
    st.mode === :diff && haskey(n.meta, "comment_id") && return THEME.diff_comment_bg
    st.mode === :comments && n.depth == 0 && haskey(n.meta, "mine") &&
        return n.meta["mine"] === true ? THEME.thread_mine_bg : THEME.thread_bg
    Face()
end

"""The row pinned over a scrolled hunk, from its header row `h`: the file, the
function git named over the hunk and its counts and tally, in the header's
faces and background - and never the `@@` range or the `↑`/`↓` marks. The
header itself pinned there reads as the hunk starting under it, when the rows
it starts with are the ones scrolled off; what stays true of every row of the
hunk is what the pin says, and the rest says "you are inside"."""
function pin_row(st::BState, h::Row, iw::Int)
    n = st.nodes[h.node]
    fn = hunk_func(n)
    pad = " "^(2 * n.depth)
    txt = "▾ " * hunk_file(n) * (isempty(fn) ? "" : "  " * fn) *
          hunk_counts(n) * row(get(n.meta, "tally", ""))
    core = rowfit(faced(txt, THEME.bold), max(1, iw - 2 * n.depth))
    bg = header_bg(st, h)
    Row(h.node, true, bg == Face() ? pad * core : hlrow(rowpad(pad * core, iw), bg),
        String(txt), 1, h.gutter)
end

"""The hunk header to pin over the pane's top row: the `nrow` of the header
of the hunk the row at `top` is in - the hunk itself, or a thread hung under
it - when that header has scrolled off above, and 0 when none has: the row is
the header, or not a hunk's, or the blank over the next one. By the nodes and
not by the mode, as `diff_size` is, so a diff still up is pinned as a diff.
`top` indexes `rrows`, which has `hdr` rows of item title first."""
function stuck_header(nodes::Vector{Node}, rrows::Vector{Row}, top::Int, hdr::Int)
    1 <= top <= length(rrows) || return 0
    r = rrows[top]
    i = r.node
    (i == 0 || (r.header && r.part == 0)) && return 0
    while i > 0
        n = nodes[i]
        n.kind === :diff && haskey(n.meta, "file") && break
        i = parentnode(nodes, i)
    end
    i == 0 && return 0
    h = findfirst(x -> x.node == i && x.header && x.part == 0, rrows)
    (h === nothing || h >= top) ? 0 : h - hdr
end

"""
    render_frame(st, w, h) -> Vector{Styled}

The whole screen, and what `render(::BState, w, h)` is. Pure. Side by side when
the terminal is wide enough, stacked otherwise, so a narrow window degrades
rather than truncating the detail into uselessness.
"""
function render_frame(st::BState, w::Int, h::Int, at::DateTime = utcnow())
    # Zero is the import row, which is why this is not the usual clamp to 1.
    st.sel = clamp(st.sel, 0, length(st.items))
    st.caret = nothing
    qcol = 0               # the query's caret on the footer row, while it is typed
    it = st.sel == 0 ? nothing : st.items[st.sel]
    # The pane sizes to its content, so it is rendered before the heights are
    # settled; only its width is known this early, and only its width is needed.
    mlines = meta_lines(st, it, metaw(w), at)
    meta_hold!(st, length(mlines), w, h)
    st.nmeta = length(mlines)
    L = layout(st, w, h)
    lw, rw, lh, rh, liw, riw = L.lw, L.rw, L.lh, L.rh, L.liw, L.riw
    if st.lmode === :filters
        frows = filter_rows(st)
        st.frow = clamp(st.frow, 1, max(1, length(frows)))
        lrows = Row[]
        for (j, (axis, _, text)) in enumerate(frows)
            on = j == st.frow && st.focus === :list && axis !== :head
            t = faced(rowfit(text, liw),
                      axis === :head ? THEME.bold : on ? THEME.focus : THEME.dim)
            push!(lrows, Row(j, true, on ? hlrow(rowpad(t, liw), THEME.cursor_active_bg) : t,
                             text, 0))
        end
        # What the row under the cursor means, at the foot: the labels are a
        # few words of this program's vocabulary, and a sentence is wanted
        # only for the row being decided about. See `filter_help`.
        # In the rows the metadata pane leaves showing, help and all: the
        # help is the row under the cursor's, and under the pane it says
        # nothing.
        fh = filter_help_h(L.lvh + 2)
        lvis, st.top = window(lrows, st.frow, st.top, L.lvh - fh)
        # Over the rows the filters scroll in, and not the help under them.
        lthumb = panethumb(st.top, L.lvh - fh, length(lrows))
        if fh > 0
            (axis, val, _) = frows[st.frow]
            help = rowwrap(filter_help(axis, val), liw)
            lvis = vcat(lvis, fill(Row(0, false, row(""), "", 0), L.lvh - fh - length(lvis)),
                        [Row(0, false, faced("─"^liw, THEME.dim), "", 0)],
                        [Row(0, false, faced(rowfit(l, liw), THEME.dim), "", 0)
                         for l in first(rowvpad(help, 0, fh - 1), fh - 1)])
        end
        ltitle = "filters"
    else
        # The import row leads, always: a list of two thousand rows is not
        # somewhere a control can be discovered at the bottom of.
        lrows = Row[Row(0, true,
                        st.sel == 0 && st.focus === :list ?
                            hlrow(rowpad(faced(rowfit(NEWROW, liw), THEME.focus), liw),
                                  THEME.cursor_active_bg) :
                            faced(rowfit(NEWROW, liw), THEME.dim),
                        NEWROW, 0)]
        # One reading of the marks for the whole frame, so a list is not
        # half-woken across its own rows; the same answer `refilter!` sorted by.
        marks = Marks(st, at)
        quiet = st.focus !== :list
        # The clock's rules, drawn above the rows that start a day. Not rows
        # of the list - a drawn row says which item it is in `listmap`, and a
        # rule is nobody's - and not kept: they are where the clock puts them
        # at this frame's `at`, and `today` turns into `yesterday` at midnight
        # with nothing moving.
        rules = list_rules(st.items, st.touched, st.sort, st.refreshed, at)
        nextrule = 1
        st.listmap = Int[0]
        for i in 1:length(st.items)
            while nextrule <= length(rules) && first(rules[nextrule]) == i
                push!(lrows, Row(-1, false, rule_row(last(rules[nextrule]), liw), "", 0))
                push!(st.listmap, -1)
                nextrule += 1
            end
            push!(st.listmap, i)
            it_ = st.items[i]
            # Whichever side has the keys: the row says which item the reading
            # pane is showing, and it went dark on `tab`, so the item being
            # read had to be found again in the list on the way back. Which
            # side is lit is the border's to say, and it does.
            on = i == st.sel
            # The guest says it is one, where every row has a space to spare:
            # a row the filters in the title would not have shown, which the
            # next list asked for will not have.
            txt = rowfit((it_.url == st.guest ? "+" : " ") * kind_mark(it_) *
                         string(it_.ref, " ", it_.title), liw)
            # Weight says whether it has been read, which is the one thing
            # about a row worth knowing before opening it and the one thing the
            # list never said: unread is bold, read is plain. Dim is left to the
            # import row, which is the only row that is not an item - two
            # thousand dimmed rows were what made the unread ones invisible
            # among them. In the quiet list the weight is the theme's
            # `quiet_bold`, which may be nothing: see `quietrow`. A row whose
            # agent rang with nobody looking is unread and in `rang` as well,
            # the colour of its `T`'s badge in the checkout picker: the one
            # unread row that is somebody waiting on you. Kept in the quiet
            # list too, since the list is quiet exactly while you are in some
            # other pane and not hearing it.
            styled = faced(faced(txt, it_.url in marks.rang ? THEME.rang : Face()),
                           seen_of(it_, marks) === :unread ?
                               (quiet ? THEME.quiet_bold : THEME.bold) : Face())
            (isempty(st.search) || st.searchin !== :list) ||
                (styled = hlspan(styled, findhits(String(styled), st.search),
                                 THEME.match_bg))
            # The cursor is a background now rather than a weight, since weight
            # is spoken for: bright-white bold among bold rows is not a cursor
            # anybody can find. Laid over the padded row the way the detail
            # pane's is, and by the same `hlrow`, which lays the background
            # under everything the row carries - a search hit keeps its own.
            #
            # And in the hue of the border with the keys while they are here,
            # grey while they are not: the border is where the eye is not, and
            # the cursor is where it is - so the bar is what says, at a glance,
            # whether `j` moves this list or the thread (2026-11-06).
            on && (styled = hlrow(rowpad(styled, liw),
                                  quiet ? THEME.cursor_bg : THEME.cursor_active_bg))
            # The whole list quieter while the keys are on the other side, on
            # top of everything else: the lit border says which side has them,
            # and a screen of equal weight had to be read for it.
            quiet && (styled = quietrow(styled))
            push!(lrows, Row(i, true, styled,
                             string(it_.ref, " ", it_.title), 0))
        end
        # The selection's drawn row, which is further down than its index by
        # the import row at the front of the list and every rule above it.
        # The cursor is kept in the rows the metadata pane leaves showing,
        # and the box is drawn whole from the same top: the rows under the
        # pane are there, covered, so when the pane goes back down the list
        # is where it was, and its border goes on showing beside the pane
        # with the thumb on it, as if nothing were over it.
        _, st.top = window(lrows, something(findfirst(==(st.sel), st.listmap), 1),
                           st.top, L.lvh)
        lvis = lrows[st.top:min(end, st.top + lh - 3)]
        lthumb = panethumb(st.top, lh - 2, length(lrows))
        ltitle = string(st.title, " ", st.sel, "/", length(st.items))
    end

    left = bordered([r.text for r in lvis], lw, lh, ltitle;
                    focused = st.focus === :list, thumb = lthumb)
    # Its box ends where its slot does, and a box taller than the slot is
    # laid over the foot of the list's - its bottom border and the rows above
    # it - rather than the list being cut short for it. The part over the list
    # is a column short of it, with the list's own right border beside it, so
    # the list reads as behind it and its scroll bar is not covered; where the
    # list ends the pane's edge steps back out to the slot's, `╰╮`. Its lines
    # are wrapped a column short everywhere (`metaw`), so the step cuts only
    # the pad.
    if L.mh > 0
        mbox = footer!(bordered(first(mlines, L.mh - 2), lw, L.mh,
                                it === nothing ? "meta" : string("meta  ", it.ref);
                                focused = false), meta_stamp(st, it, at))
        keep = L.my - L.ly
        if keep < lh
            box = TermInput.boxstyle()
            edge(c) = faced(TermInput.pinned(c), TermInput.CHROME[].quiet)
            for k in 1:(lh - keep + 1)
                y = keep + k
                mbox[k] = rowcat(rowhead(mbox[k], lw - 2),
                                 y <= lh ? rowcat(edge(k == 1 ? box.top.right : box.mid.right),
                                                  rowtail(left[y], 1)) :
                                           rowcat(edge(box.bottom.left), edge(box.top.right)))
            end
        end
        resize!(left, keep)
        append!(left, mbox)
    end
    right = detail_pane(st, it, rw, rh, st.focus === :detail, at)

    # The footnote rows link themselves, in `nodelines`. What is left for
    # `linkify` is a url *written in the prose* - which happens when a comment
    # links a url to itself, the shape GitHub's own autolinking produces - and
    # there the text on screen is the whole url. So the display form is the url,
    # and no elided string is ever matched against anything.
    links = Pair{String,String}[]
    for n in st.nodes, u in n.urls
        push!(links, u => u)
    end

    # Split the way the keys themselves divide: what shows you something, then
    # what changes something. The status keeps the bottom row, where it has
    # always been and where the eye already goes for it.
    # Worst-first is the wrong order for a line that gets cut on a narrow
    # screen: `j/k` is the key nobody needs told, so the navigation runs at
    # the end and what is worth reading is at the front. `?` is at the very
    # front, because it is the key that names the rest, and it took `g/G`'s
    # place under the rule below: the help says it. `q`, `tab`, `l` and
    # `⇧j/k` are not here for the same reason - the help says them, `l`
    # is offered on the failing job's own row, and the columns were wanted.
    # What is applied is on the title bar, and was here too. One copy: the axes
    # are sets now, so the summary is as long as the selection rather than one
    # word, and this row was already being cut at 200 columns with `M` on it.
    keys1 = string("? help \u00b7 f filters \u00b7 \' views \u00b7 w sort \u00b7 ",
                   "d diff \u00b7 h thread \u00b7 p pushed \u00b7 c checks \u00b7 [/] context \u00b7 ",
                   "y copy \u00b7 / search/jump \u00b7 ",
                   # What `\u21b5` does depends on where the cursor is, and a
                   # footer that names only one of the three is why the row at
                   # the top of the list needed explaining twice.
                   st.focus === :detail ? "\u21b5 fold \u00b7 " :
                   st.sel == 0 ? "\u21b5 import \u00b7 " : "\u21b5 read \u00b7 ",
                   "n/N node \u00b7 ",
                   "j/k line \u00b7 space/b page")
    b = st.batch
    nb = b === nothing ? "" : string("(", b.n, ")")
    # `I import` is not in here, and is the only key that is not: its control is
    # the row at the top of the list, permanently on screen and saying what it
    # does. A second copy of it costs the row that the keys which have no such
    # row are competing for.
    keys2 = string("C comment \u00b7 A review", nb, " \u00b7 M merge \u00b7 L labels \u00b7 e done/not done \u00b7 u update all \u00b7 R reload \u00b7 s snooze \u00b7 ",
                   "z undo", isempty(st.undos) ? "" : string("(", length(st.undos), ")"),
                   " \u00b7 v note \u00b7 x archive \u00b7 o code \u00b7 t term \u00b7 T agent \u00b7 \" worktrees \u00b7 ",
                   # With `M` on it this row was 194 columns and everything
                   # past `t term` was cut below 160. Both rows are over
                   # budget, so the next key added has to take somebody's place
                   # rather than be appended - and what it should take is
                   # decided by row one's rule, which is that the keys nobody
                   # needs told run at the end.
                   "m mouse ", st.mouse ? "on" : "off")
    # A logged error, or a theme that did not load, outranks both: it is
    # standing, and stays until the file naming it is deleted or the line is
    # fixed.
    # `oneline` is not belt and braces: a status set from an exception carries
    # whatever newlines `showerror` put in it, and one of those in a one-row
    # field makes the frame taller than the screen.
    note = standing_note(at, st.failing)
    msg = oneline(isempty(note) ? st.status : note)
    foot1 = faced(rowfit(keys1, w), THEME.dim)
    foot2 = if st.typing
        # The query line, with the terminal's cursor in it: `viewcursor` puts
        # it at the column the field says, on the row the footer lands on.
        #
        # The count of what is folded away belongs *here*, while there is still
        # a decision to make about it. After enter it is always zero, because
        # committing is what opens them.
        found = st.searchin === :detail ? length(match_rows(st, riw)) : length(st.items)
        unit = st.searchin === :detail ? (found == 1 ? " match" : " matches") :
                                         (found == 1 ? " item" : " items")
        tally = isempty(st.search) ?
                (st.searchin === :detail && !isempty(st.lastsearch) ?
                     string("↑ /", st.lastsearch, " · ") : "") :
                string(found, unit,
                       st.hidden > 0 ? string(" (+", st.hidden, " folded)") : "", " · ")
        trail = string("   ", tally, st.hidden > 0 ? "↵ opens them" : "↵ keep", " · esc drop")
        # The field scrolls sideways rather than being cut at the screen's
        # edge, which is where the cursor is while typing - so it gets what the
        # tally leaves, and never so little that the query is what is lost.
        fw = max(w - 1 - textwidth(trail), min(w - 1, 20))
        f, fc = TermInput.field(TermInput.text(st.query), TermInput.column(st.query), fw)
        qcol = 1 + fc
        faced("/", THEME.bold) * f * faced(trail, THEME.dim)
    elseif !isempty(st.search) && isempty(msg)
        # Only when there is nothing to say. A live search is *standing*
        # information - it is re-derived every frame and the query is on screen
        # anyway - while a status is something that just happened and will not
        # happen again. Held the other way round, an answer to a key press
        # ("`claude` is not on PATH") never appeared at all, and the key looked
        # broken rather than refused.
        nmatch = st.searchin === :detail ? length(match_rows(st, riw)) : length(st.items)
        faced("/" * st.search, THEME.bold) *
            faced(string("  ", nmatch,
                         st.searchin === :detail ?
                             string(nmatch == 1 ? " match · " : " matches · n/N steps them · ") :
                             (nmatch == 1 ? " item · " : " items · "),
                         "/ to search again"), THEME.dim)
    else
        faced(rowfit(isempty(msg) ? keys2 : msg, w), THEME.dim)
    end
    foot2 = faced(rowfit(foot2, w), THEME.dim)
    # Padded to the screen as well as laid out to it: the columns add up to `w`
    # by construction, and this is what keeps a frame the width of the terminal
    # if they ever stop.
    body = Styled[rowpad(r, w) for r in
                  (L.side ? [left[i] * right[i] for i in 1:min(length(left), length(right))] :
                            vcat(left, right))]
    # Row 1 is a title bar so that selecting the top line in tmux - which
    # scrolls the pane to make room for its own status line - never lands on
    # content. Everything real starts at row 2.
    bar = if it === nothing
        " worklog  " * faced(string(length(st.items), " items"), THEME.dim)
    else
        # The kind between the number and the title, as on the pane's own
        # header: it is the one thing about the item the number does not say.
        " " * faced(osc8(weblink(it), it.ref), THEME.bold) * "  " * kind_phrase(it) * "  " *
            faced(osc8(weblink(it), it.title), THEME.bold) * "  " *
            faced(string("[", filter_summary(st.filters, st.sort), "]"), THEME.dim)
    end
    # The last refresh at the right-hand end, and the running one: a fact
    # about the whole list that stands, where the status row is one line the
    # next key replaces. Not at the title's expense - on a narrow screen the
    # stamp goes before the title does.
    tail = refresh_stamp(st, at)
    room = w - rowwidth(tail)
    room < 40 && (tail = row(""); room = w)
    # Clamp to the terminal rather than trusting the arithmetic: on a very short
    # terminal the pane minimums add up to more than there is room for, and a
    # frame taller than the screen scrolls the title bar off the top.
    # The first-run banner, a row of its own over the keys while nothing is
    # polled (`start_note`), which `layout` has left room for.
    start = start_note(st.polled)
    banner = isempty(start) ? Styled[] : Styled[rowpad(faced(rowfit(start, w), THEME.accent), w)]
    all_ = vcat(Styled[rowpad(bar, room) * tail], body, banner,
                Styled[rowpad(foot1, w), rowpad(foot2, w)])
    qcol > 0 && length(all_) <= h && (st.caret = (length(all_), qcol))
    Styled[linkify(r, links) for r in first(rowvpad(all_, w, h), h)]
end

"""
    linkify(row, links) -> Styled

Make a url *written in the prose* a hyperlink, so it can be followed rather
than only read.

The footnote rows under a comment are not this function's work: they are
built in `nodelines`, which holds the url and the text standing for it at the
same moment and links one to the other by identity. Matching text is for what
only the finished frame has, which is the body of a comment that linked a url
to itself - the shape GitHub's own autolinking produces - where the url is both
the target and the words. So a display form here is the url itself, and no
elided string is ever matched against anything.

Done last, on each finished row, where a url wrapped across two rows is not
one run of text and so is not found; it was not found before this either.

A link is an annotation over the text and not bytes in it, so nothing here can
write one inside another: every comment header is a link to its own permalink,
and a url written in one comment is very often the permalink of another -
nanosoldier replies with a link to the `runbenchmarks()` comment that asked.
When links were escapes, a second `\\e]8;;` inside the first terminated it early
and printed the rest as characters nothing had measured - a row 224 columns
wide in a 150-column terminal. Here a match that is already inside a link is
left alone, and so is one inside a pane's verbatim row, which is its child's.

The links are one per url per *node*, so a url cited in four comments arrives
four times; the list is deduplicated and taken longest first, so a url that is
the head of another - an issue, and a comment on that issue - cannot take the
match from it.
"""
function linkify(r::AbstractString, links)
    x = row(r)
    isempty(links) && return x
    str = x.string
    targets = unique!(sort!([String(d) => String(u) for (d, u) in links if !isempty(d)];
                            by = p -> (-length(first(p)), first(p))))
    for (d, u) in targets
        occursin(d, str) || continue
        at = 1
        while (f = findnext(d, str, at)) !== nothing
            lo, hi = first(f), last(f) + ncodeunits(str[last(f)]) - 1
            taken = any(a -> (a.label === :link || a.label === :verbatim) &&
                             !isempty(intersect(a.region, lo:hi)), anns(x))
            taken || (x = linkrange(x, lo:hi, u))
            at = hi + 1
        end
    end
    x
end
