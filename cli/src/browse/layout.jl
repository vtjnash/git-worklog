# Where things are on screen. Pane widths, the split, hit-testing a click back
# to a pane, the selection, highlighting, and finding the url under a column.

"""The widest the item list is ever drawn.

Refs and titles, and neither gets longer on a bigger screen. Past this the
column is padding, and padding taken from the thread beside it.
"""
const LIST_MAX = 52

"""The widest the thread is drawn *beside a child*.

Half again the list's own cap, which is enough for a comment to read as prose
and not so much that a line runs the width of a page. Only `split_box` uses it:
with no child there, the thread is the column that fills.
"""
const DETAIL_MAX = 78

"""
    panewidths(w) -> (side, lw, rw)

How wide the two columns are. `side` is false below the width where two columns
are worth having, and then each pane is the full screen with the panes stacked.

**The left column is the one with a cap; the right fills what is left.** The
list is bounded twice - never past half the screen, and never past `LIST_MAX` -
because refs and titles do not get longer on a bigger display, and every column
past that is padding taken from the thread. The thread has no cap here: it is
what a wider screen is *for*, and giving it the remainder is what keeps the
frame exactly as wide as the terminal.

`split_box` divides on the same rule one level out, with the thread as the
capped column and the terminal as the one that fills.
"""
function panewidths(w::Int)
    w >= 110 || return (false, w, w)
    lw = min(w ÷ 2, LIST_MAX)
    (true, lw, w - lw)
end

leftw(w::Int) = panewidths(w)[2]

"""What the metadata pane's lines are wrapped to: its inner width where it is
drawn over the list, a column short of the list's, which is the narrower of
the two widths its rows are drawn at (`layout`)."""
metaw(w::Int) = leftw(w) - 5

"""
    layout(w, h, nmeta, hold = nmeta) -> NamedTuple
    layout(st, w, h)

Where the three panes sit, in screen coordinates.

Shared by `render_frame` and the mouse handler because the two must agree
exactly: a click only maps to the row under it if the geometry it is measured
against is the geometry that was drawn. This used to be worked out twice, and
the copies had drifted - the key handler measured the detail pane six columns
narrower than the renderer did, so long lines wrapped differently in the two and
`n`, `↵` and `[`/`]` acted on the wrong node once a thread ran past a screenful.
The second form is the one to call with a state to hand: the frame's own
numbers, so nothing can pass the one and forget the other.

The metadata pane goes under the item list rather than beside the detail: ten
item numbers at a time is plenty, and the thing being read is the one that wants
the full height. It has a slot there `hold` lines tall - `meta_hold!`'s answer -
and the list keeps the rest, so the list is the height the hold says and not
the height this item says. An item with more than `hold` lines, `nmeta`, has its
pane drawn up over the foot of the list rather than the list being shortened
under it: the box is taller and its bottom stays where the slot's is. `lvh` is
how many of the list's rows that leaves showing, which is what the list keeps
its cursor within; the box is `lh` all the same, so its window and its scroll
bar stay where they were. Never so far up that fewer than three show, as the
pane never took more than that from the list when it was sized to each item.
The part of it over the list is a column short of the list's, which the frame
draws: the list's right border goes on showing beside it, and the scroll bar
on it, so where the list is stays on screen while what is in it is covered.
Its lines are wrapped to that narrower width always (`metaw`), so they are the
same lines either way and how many there are does not depend on where they
are drawn.
"""
function layout(w::Int, h::Int, nmeta::Int = 0, hold::Int = nmeta; foot::Int = 2)
    side, lw, rw = panewidths(w)
    # Row 1 is the title bar and the last two the footer; panes fill the rest.
    # The key help outgrew one line, and letting it truncate hid half of it.
    # A third footer row is the first-run banner, while nothing is polled.
    bodyh = max(6, h - 1 - foot)   # title bar, panes, then the footer
    if side
        # The detail keeps the full height; the left column is split between the
        # list and the metadata's slot, which takes what is held and leaves the
        # rest.
        slot = clamp(hold + 2, 3, max(3, bodyh - 5))
        lh, rh = bodyh - slot, bodyh
    else
        lh = clamp(bodyh ÷ 3, 3, 12)
        rest = bodyh - lh
        # Three stacked panes need the room to be three panes. Below that the
        # metadata goes rather than squeezing what is being read.
        slot = rest >= 9 ? clamp(hold + 2, 3, rest - 6) : 0
        rh = rest - slot
    end
    mh = slot == 0 ? 0 : clamp(nmeta + 2, slot, max(slot, slot + lh - 5))
    (side = side,
     lw = lw, lh = lh, lx = 1, ly = 2, lvh = lh - 2 - (mh - slot),
     mw = lw, mh = mh, mx = 1, my = 2 + lh + slot - mh,
     rw = rw, rh = rh, rx = side ? lw + 1 : 1, ry = side ? 2 : 2 + lh + slot,
     liw = lw - 4, miw = lw - 4, riw = rw - 4,   # inner: 1 border + 1 pad a side
     page = max(1, rh - 3), lpage = max(1, lh - 3 - (mh - slot)))
end

layout(st::BState, w::Int, h::Int) =
    layout(w, h, st.nmeta, st.metahold; foot = isempty(start_note(st.polled)) ? 2 : 3)

"""
    meta_hold!(st, n, w, h) -> Int

How many lines the metadata pane's slot is laid out for, when it has `n` to
show: the most it has shown at this size of terminal, up to half the left
column.

The pane sizes to its content, and its content is a different length on
nearly every item - a pull request has reviews and checks and an issue has
neither, one has labels and the next a stack, and the reviewers land a beat
after the cursor does. Sized to each, the list above it changed height on
every `j`: over the real corpus, 267 of 310 neighbouring rows differed. So the
list's window was moved by the pane under it as well as by the cursor - near
its bottom it jumped by the difference, back and forth - and the scroll bar's
thumb was resized on every row. Held at its tallest, the slot grows a few
times as the cursor first meets an item with more to say, and then holds
still; a shorter item leaves the rest of the box blank.

Up to half, and not up to what leaves the list its ten rows: held at its
tallest *without* a bound that low, one long pull request kept three
quarters of the column for the rest of the session. Past half, the item's
pane is drawn over the list for as long as it is selected (`layout`), and
the slot does not follow it. Stacked, it is half of what the detail and it
share, the detail being what is read.

Forgotten when the terminal changes size, since the lines are wrapped to its
width and the bound is its height.
"""
function meta_hold!(st, n::Int, w::Int, h::Int)
    (w, h) == st.metaholdat || (st.metahold = 0; st.metaholdat = (w, h))
    L = layout(w, h, 0)
    cap = (L.side ? L.lh + L.mh : L.mh + L.rh) ÷ 2 - 2
    st.metahold = max(st.metahold, min(n, cap))
end

"""
    beside_layout(lw, h) -> NamedTuple

The geometry of the detail pane drawn as the left column beside a hosted pane
or a composer: `lw` columns and the full height, starting at the top left,
with no list and no metadata pane. The same shape `layout` gives, so `hitpane`
and the mouse handler read either; the two absent panes are zero wide, which
is a rectangle nothing lands in.
"""
beside_layout(lw::Int, h::Int) =
    (side = true,
     lw = 0, lh = 0, lx = 1, ly = 1,
     mw = 0, mh = 0, mx = 1, my = 1,
     rw = lw, rh = h, rx = 1, ry = 1,
     liw = 0, miw = 0, riw = lw - 4,
     page = max(1, h - 3), lpage = 1)

"""
    hitpane(L, x, y) -> (pane, row, col) or nothing

Turn a screen position into a pane and a position inside its content area.
`row` is 1-based within the pane's content, so it indexes the window that pane
last drew; `col` likewise. Borders, the title bar and the footer return nothing.
The metadata pane is asked first, border and all, because it may be drawn over
the foot of the list: what is under the pointer there is the pane on top.
"""
function hitpane(L, x::Int, y::Int)
    for (which, px, py, pw, ph, iw) in ((:meta, L.mx, L.my, L.mw, L.mh, L.miw),
                                        (:list, L.lx, L.ly, L.lw, L.lh, L.liw),
                                        (:detail, L.rx, L.ry, L.rw, L.rh, L.riw))
        (px <= x <= px + pw - 1 && py <= y <= py + ph - 1) || continue
        py + 1 <= y <= py + ph - 2 || return nothing
        c = x - px - 1
        return 1 <= c <= iw ? (which, y - py, c) : nothing
    end
    nothing
end

"The selected rows in `nrow` coordinates, low to high, or nothing."
selrange(st::BState) = (st.sela == 0 || st.selb == 0) ? nothing :
                       (min(st.sela, st.selb), max(st.sela, st.selb))

clearsel!(st::BState) = (st.sela = 0; st.selb = 0; st.anchor = 0; drag_edge!(st, 0); nothing)

"""Carry the cursor and the selection across a change of pane width.

`nrow`, `anchor`, `sela` and `selb` are indices into the rows, and the rows are
made again at whatever width the pane is drawn at: the thread wrapped to half
the screen beside a composer has other rows than the same thread wrapped to
the browser's own pane, and an index taken against one names some other line
in the other. That is what put the highlight on the wrong rows once `C` was
open - the comment itself was right, resolved before the pane moved.

Each index is turned back into what it stood on - a node and the written line
within it, the way `hunk_line_at` counts - at the width it was taken at, and
forward into a row at the new one. The low end of a selection lands on the
first row of its line and the high end on the last, so a line the new width
wraps across more rows is still covered whole, which is what `y` copies and
`c` comments on either way.
"""
function rewrap!(st::BState, from::Int, to::Int)
    (from <= 0 || from == to) && return
    old, new = rows(st.nodes, from), rows(st.nodes, to)
    (isempty(old) || isempty(new)) && return
    st.nrow = samerow(old, new, st.nrow, false)
    st.anchor > 0 && (st.anchor = samerow(old, new, st.anchor, false))
    if st.sela > 0 && st.selb > 0
        a, b = st.sela, st.selb
        st.sela = samerow(old, new, a, a > b)
        st.selb = samerow(old, new, b, b >= a)
    end
    nothing
end

"""Where row `j` of `from` stands in `to`: the first row of the same written
line of the same node - or its last, with `last`. The rows of a node at either
width run over the same written lines, each starting a `part == 0` row, so the
line is its ordinal among those; ordinal zero is the spacer row above a
top-level header, which is the node's first row."""
function samerow(from::Vector{Row}, to::Vector{Row}, j::Int, last::Bool)
    j = clamp(j, 1, length(from))
    node = from[j].node
    k = count(i -> from[i].node == node && from[i].part == 0, 1:j)
    idx = findall(r -> r.node == node, to)
    isempty(idx) && return clamp(j, 1, length(to))
    starts = filter(i -> to[i].part == 0, idx)
    (k == 0 || isempty(starts)) && return first(idx)
    k = min(k, length(starts))
    last || return starts[k]
    k < length(starts) ? starts[k + 1] - 1 : idx[end]
end

"""Rebuild the selected text from the nodes rather than from the screen.

One line out per *logical* line covered: a paragraph the pane wrapped across
five rows comes back as the single line it was written as, without the borders
between panes and without the colours. A selection that begins partway into a
wrapped line still takes the whole line, because the wrap point is ours.

As it was *written*, which is not as it is drawn: a list's `- `, a quote's
`> `, the `**` round a bold span, and the fences round a code block when the
copy goes outside it - `TermInput.copytext`, which leaves a copy all inside
one block its code alone. The header of a block lifted out of a comment
(`julia  9 lines`) is ours, and stands for the fence: it is left out of a
copy that takes any line of the block.
"""
function selection_text(st::BState, w::Int)
    r = selrange(st)
    r === nothing && return ""
    rs = rows(st.nodes, w)
    isempty(rs) && return ""
    a, b = clamp(r[1], 1, length(rs)), clamp(r[2], 1, length(rs))
    TermInput.copytext(copylines(st.nodes, rs[a:b]))
end

"""The `(written, fence)` of each logical line among `rs`, for `copytext`: the
first row of each, and the first row of all even partway into its line."""
function copylines(nodes::Vector{Node}, rs::AbstractVector{Row})
    fenced = Set(r.node for r in rs if !r.header && !isempty(r.fence))
    out = Tuple{String,String}[]
    for (k, r) in enumerate(rs)
        (k == 1 || r.part == 0) || continue
        r.header && r.node in fenced && haskey(nodes[r.node].meta, "lang") && continue
        push!(out, (r.written, r.fence))
    end
    out
end

"""Lay a background under a whole row: the row's own faces are merged over
it, so a colour inside the row stays and the background runs under all of it -
a search hit inside the cursor's row keeps its own, and the cursor's goes on
round it."""
hlrow(s::AbstractString, bg::Face) = faced(s, bg)

"""Rows of fixed columns: `cells`, a matrix, each column `widths` wide and a
space from the next - `tablerows` in a box of spaces, with the space at each
end taken off. A cell is cut to its column, or with `wrap = true` wrapped in
it, so it is counted in display columns and keeps its faces. A vector of cells
is one row. The rest of the keywords are `tablerows`', `faces` and `justify`
among them, one for every column or a vector."""
function columns(cells::AbstractMatrix, widths; wrap::Bool = false, kw...)
    rs = tablerows(cells; widths, wrap, pad = 0, box = TermInput.BOXES.NONE,
                   rules = :never, top = false, bottom = false, kw...)
    Styled[rowhead(rowtail(r, rowwidth(r) - 1), rowwidth(r) - 2) for r in rs]
end
columns(cells::AbstractVector, widths; kw...) =
    only(columns(permutedims(cells), widths; kw...))

"""Lay `quiet` under a whole row - the list while the keys are on the reading
side. The cursor stays under it, and so does the weight where the theme gives
`quiet_bold` one: the row is drawn with that in place of `bold` first, since
`bold` in a 256-colour theme carries the full foreground and would come out
white over any grey laid under it, and `bold` over the `dim` attribute is the
pair terminals disagree about. So the list says the same things, quieter, and
that it is not where the keys go."""
quietrow(s::AbstractString) = faced(s, THEME.quiet)

"""Lay a background over given ranges of a row's characters, *over* what the
row has there: a match inside coloured text is marked whatever its colour, and
`hlrow` can still lay the cursor's background under the rest."""
function hlspan(s::AbstractString, ranges::Vector{UnitRange{Int}}, bg::Face)
    x = row(s)
    isempty(ranges) && return x
    str = x.string
    n = length(str)
    for r in ranges
        lo, hi = max(first(r), 1), min(last(r), n)
        lo > hi && continue
        b = nthind(str, lo)
        e = nthind(str, hi)
        x = overlaid(x, b:(e + ncodeunits(str[e]) - 1), bg)
    end
    x
end

"The byte index of the `k`th character of `s`."
nthind(s::AbstractString, k::Int) = nextind(s, 0, k)

"""Character range of a row's own text within the line it came from.

A row shows a *contiguous* piece of `src`: the wrapping only ever cut the line,
it never rewrote it. So the piece can be found by looking for it, and neither
`rowwrap` nor `markdown_rows` has to be taught to report offsets.

`from` carries a cursor along the logical line so that a row repeating text from
earlier in the same line lands on its own copy. `indent` is the depth padding
`rows` added, which is not part of the source. Trailing space is not either:
`src` is stripped of it and a row may be padded out to the pane.

A space on the row is a tab in `src` as well: prose draws a tab as one, as
GitHub does, and is still a piece of its line character for character.
`nothing` when the row is not a piece of its source at all - a footnote row
shows an elided URL; a diff's row shows a tab as the spaces to its stop
(`detab`) - and the caller falls back to marking what is visible.
"""
function row_span(row::Row, indent::Int, from::Int)
    full = collect(String(row.text))
    length(full) > indent || return nothing
    body = collect(rstrip(String(full[(indent + 1):end])))
    hay, m = collect(row.src), length(body)
    m == 0 && return nothing
    for i in max(1, from):(length(hay) - m + 1)
        ok = true
        for j in 1:m
            h = hay[i + j - 1]
            h == body[j] || (h == '\t' && body[j] == ' ') || (ok = false; break)
        end
        ok && return i:(i + m - 1)
    end
    nothing
end

"""A url written in text. Deliberately not a parser: what is wanted is the run
of characters somebody would have clicked on, and the closers are the ones that
end a url in prose rather than the ones a url may not contain."""
const URL_RE = r"https?://[^\s<>\"'`\)\]}]+"

"""Where in a row's written line a click at display column `col` landed, as a
character index into `src`, or 0.

The answer comes out of `src` and not off the row, because wrapping cuts a long
line in half and half of one is not what anybody pointed at. That is the same
reason `row_span` exists, and it is what maps the column back.
"""
function src_at(st::BState, r::Row, col::Int)
    txt = String(r.text)
    isempty(txt) && return 0
    ind = 2 * st.nodes[clamp(r.node, 1, length(st.nodes))].depth
    # Display column to character index, walking widths rather than counting
    # characters: one wide character earlier on the row moves everything after it.
    # By the row's measure, in which a tab is the one column it is drawn in.
    ci, acc = 0, 0
    for (k, c) in enumerate(txt)
        acc += rowwidth(string(c))
        acc >= col && (ci = k; break)
    end
    ci == 0 && return 0
    sp = row_span(r, ind, 1)
    # Through the span when the row is a piece of its source, and straight
    # across when it is not.
    j = sp === nothing ? ci : first(sp) + (ci - ind) - 1
    (j < 1 || j > length(r.src)) ? 0 : j
end

"""The url a click at display column `col` landed on, or empty.

Two kinds of link are answered for here and neither is an OSC 8 hyperlink: a
node header is one of those and the terminal follows it itself, but a url
written in a body is not, and owning the mouse means it can be *acted on*
rather than handed to a terminal that may or may not know what to do with it.

A footnote row shows an elided url and carries the whole one in its source, so
anywhere on that row is that link. Anything else is a url written in the text,
where a click has to land inside it - the rest of the row is prose somebody may
want to select instead.

The answer comes out of `src` and not off the row, because wrapping cuts a long
url in half and half a url is the one thing that is useless once pasted. That is
the same reason `row_span` exists, and it is what maps the column back.
"""
function link_at(st::BState, r::Row, col::Int)
    fn = match(r"^\[\d+\]\s+(\S+)\s*$", r.src)
    fn === nothing || return String(something(fn[1]))
    j = src_at(st, r, col)
    j == 0 && return ""
    for m in eachmatch(URL_RE, r.src)
        lo = length(SubString(r.src, 1, prevind(r.src, m.offset))) + 1
        lo <= j <= lo + length(m.match) - 1 && return String(m.match)
    end
    ""
end

"""The word a double click landed on: the run of non-space around it.

Whitespace-delimited rather than by letters, because what gets double-clicked
here is a path, an identifier with a dot in it, a `repo#1234`, a sha - and a
"word" that stops at the punctuation inside those is one that has to be
reassembled by hand after pasting. A url is a word too, and the whole of one:
`link_at` answers first, so a click inside one copies past the wrapping.

Sentence punctuation is trimmed off the end and a code span's backticks off
both: `typeinfer.jl:544,` is a comma somebody wrote after the thing they meant,
and the backticks say the thing is code rather than being part of it. A copy of
a whole line keeps them, deliberately - see the code-span note in `markdown.jl`
- because there the formatting is what is being copied. One word is not.
"""
function word_at(st::BState, r::Row, col::Int)
    u = link_at(st, r, col)
    isempty(u) || return u
    j = src_at(st, r, col)
    (j == 0 || isspace(r.src[j])) && return ""
    lo = hi = j
    while lo > firstindex(r.src)
        p = prevind(r.src, lo)
        isspace(r.src[p]) && break
        lo = p
    end
    while hi < lastindex(r.src)
        q = nextind(r.src, hi)
        isspace(r.src[q]) && break
        hi = q
    end
    String(strip(c -> c == '`', rstrip(c -> c in ".,;:!?", r.src[lo:hi])))
end

"""What the copy mark on a header copies: the node as written, and everything
nested under it - which is exactly what folding that header hides.

Bodies and not headers: a comment's header is a byline and a peek at the words
below it, and a code block's is `julia  9 lines`. Neither is anything anybody
wants in a paste.

A hunk is the exception, and copies only its own lines. What is nested under one
is a conversation *about* the code rather than part of it: `attach_comments`
puts the review comments there so that they fold with the hunk, which is a
choice about the screen and not a claim that they are the same thing.
"""
function node_text(nodes::Vector{Node}, i::Int, w::Int)
    n = nodes[i]
    idx = [i]
    if n.kind !== :diff
        for j in (i + 1):length(nodes)
            nodes[j].depth > n.depth || break
            push!(idx, j)
        end
    end
    out = Tuple{String,String}[]
    for j in idx
        nj = nodes[j]
        nodelines(nj, max(20, w - 2 * nj.depth))    # which is what fills `srcs`
        isempty(out) || push!(out, ("", ""))
        for (part, _, written, fence) in nj.srcs
            part == 0 && push!(out, (written, fence))
        end
    end
    # A block lifted out of the comment is fenced again, as it was written;
    # copied from its own header, it is the code alone.
    TermInput.copytext(out)
end

"""Put text on the clipboard.

OSC 52, which is the one copy that works from inside a terminal somebody else
owns - over ssh, and through tmux. It is disabled by default in some terminals,
which is why every caller also says in the footer what it put there.
"""
clip(term, text::AbstractString) = write(term, string("\e]52;c;", Base64.base64encode(text), "\a"))

"""Every place `q` appears in `text`, as ranges of plain characters.

A string is a substring (the list's search); a `Regex` is the detail pane's
(`searchre`), and a match of nothing marks nothing."""
function findhits(text::AbstractString, re::Regex)
    out = UnitRange{Int}[]
    isempty(text) && return out
    for m in eachmatch(re, text)
        isempty(m.match) && continue
        lo = length(text, 1, prevind(text, m.offset)) + 1
        push!(out, lo:(lo + length(m.match) - 1))
    end
    out
end
function findhits(text::AbstractString, q::AbstractString)
    out = UnitRange{Int}[]
    (isempty(q) || isempty(text)) && return out
    hay, needle = lowercase(text), lowercase(q)
    n = length(needle)
    start = 1
    cs = collect(hay)
    while start + n - 1 <= length(cs)
        if String(cs[start:(start + n - 1)]) == needle
            push!(out, start:(start + n - 1))
            start += n
        else
            start += 1
        end
    end
    out
end
