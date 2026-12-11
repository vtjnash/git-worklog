# --- ? -------------------------------------------------------------------------

"""The keys, on one screen, for the reader who has forgotten one.

The footer names every key and is over budget doing it - two rows cut below
160 columns, and each key added there has to take one away. This is where the
rest of the sentence goes: what a key does and what it does *not*, which a
footer of `s snooze` cannot say. It is the README's table, kept in step by hand
(`test/suite/frame.jl` reads both), and grouped the way the keys divide: what
looks, what changes this machine, what reaches GitHub.

A dialog, so it stacks on whatever was under it and hands the keys back when
it closes - which any key does, except the ones that scroll it on a short
screen. Not `q`: `q` here closes the help and not the program, since a key
that reads "quit" in a box about keys is exactly the one to press by accident.
"""
mutable struct HelpView <: View
    top::Int
end
HelpView() = HelpView(1)

"""`(keys, what)` rows, or a bare heading, in the order the box shows them."""
const HELP = Union{String,Tuple{String,String}}[
    "Lowercase keys look, or change this machine, and reach no further.",
    "Uppercase keys reach GitHub, most of them, and what they do there is done in your name.",
    "",
    "moving",
    ("j/k  g/G", "line · top and bottom;  space/b  a page"),
    ("tab", "the keyboard between the list and the detail"),
    ("^j/^k", "the next and previous item, from the detail too"),
    ("↵", "on an item: read it · in the detail: fold · on the row above the first item: import"),
    ("n/N", "next and previous node, or search match"),
    ("/", "search; a bare number in the list jumps to that item, past any filter · in the detail a regex (\\C first: match case), and ↑ or an empty one is the last again"),
    "",
    "looking",
    ("h  d  p  c", "the thread, its history · the diff · what was pushed since you last looked · the checks"),
    ("d d  p p", "on the diff, which commits - shift for a run · on what was pushed, compared from where"),
    ("[  ]  l", "widen a hunk's context · fetch a failing Buildkite job's log"),
    ("f", "the filter pane; c there clears it, ↵ toggles a box or turns a value [+]/[-]/[ ], n/N jump a group"),
    ("'  1-9 0", "views · the first ten of them"),
    ("`  ~", "back and forward through where you have been: lists, jumps, rows you stopped on"),
    ("w", "cycle the order: when it moved · that or when you acted · when you acted · url"),
    ("y  ⇧j/⇧k  m", "copy the selection · extend it by rows · give the mouse back to the terminal"),
    "",
    "changing this machine",
    ("e", "done ↔ not done"),
    ("s", "snooze: 3d, 2w, 6mo, a date; wakes then, or when it moves, whichever is first"),
    ("x", "file it away, and back; a filed item that moves is unread again. On a notice, e and x dismiss it"),
    ("v  o", "edit the note in \$VISUAL/\$EDITOR · open the checkout in VS Code; on a diff line, that diff at that line; on a commit in a list of them, that commit"),
    (";", "set a field: the tracking level (this machine); the milestone, an assignee, a reviewer, the state, the title (GitHub)"),
    ("z  Z", "undo the last local action · redo it, until the next action"),
    ("u  R  I", "refresh everything in the background · reload this item · import an item by url; it lands unread"),
    ("t  T  \"", "a shell · an agent on the item's worktree · the worktree list, on the row it was left on; h there goes to a row's item, n N to the next or last repo, ` ~ back and forward"),
    "",
    "reaching GitHub",
    ("C", "comment; on a selection in a diff, a review comment on that range"),
    ("A  L  M", "review: 1-3 a verdict with a note, 4 approve as is, 5 send the draft as it stands, 6 throw it away (asks) · labels, ↵ marking each and ^s or ⌥↵ sending · merge"),
    "",
    "in a hosted pane, ^] is the prefix",
    ("^]tab  ^][", "the thread beside it, and back"),
    ("^]q  ^]K  ^]a", "leave it running · end it · full screen;  ^]r re-reads, ^]] sends ^]"),
    "",
    ("q", "quit; asks first, and about an unsent draft review if there is one"),
    ("?", "this"),
]

"""The rows as drawn, wrapped to the box: a heading is bold, a key is in a
column of its own, and a description longer than the rest of the row continues
under itself rather than under the key."""
function help_rows(iw::Int)
    kw = 14                                         # the key column
    out = Tuple{Styled,Face}[]                      # (text, style)
    for e in HELP
        if e isa String
            push!(out, isempty(e) ? (row(""), Face()) : (row(e), THEME.bold))
        else
            k, what = e
            # Two spaces between the columns: the key's own is one of them.
            for l in columns(Any[k what], [kw + 1, iw - kw - 2]; wrap = true,
                             faces = [THEME.focus, Face()])
                push!(out, (l, Face()))
            end
        end
    end
    out
end

"""How many rows fit inside the box on a screen `h` tall: the head, the foot
and the hint take three, and one row of air above and below is what says it
is a box on a screen rather than the screen."""
help_page(h::Int) = max(1, h - 5)

function render(v::HelpView, w::Int, h::Int)
    b = dialogbox(w; width = 96)
    rs = help_rows(b.iw)
    n = length(rs)
    _, v.top, win = listwindow(n, v.top, v.top, help_page(h))
    out = Styled[b.head("keys")]
    for i in win
        t, s = rs[i]
        push!(out, b.row(t, s))
    end
    push!(out, b.foot())
    more = n > length(win)
    push!(out, b.hint(more ? string("j/k scroll · ", last(win), " of ", n,
                                    " · any other key closes") :
                             "any key closes"))
    centred(out, w, h)
end

"""The rows of the page and how many fit: the bounds `j` and the wheel scroll
it within. Scrolled as a list whose cursor is its top, which keeps it full."""
function help_size(ctrl::Controller)
    h, w = displaysize(ctrl.term)
    (length(help_rows(dialogbox(w; width = 96).iw)), help_page(h))
end

function scroll_help!(v::HelpView, to::Int, ctrl::Controller)
    n, page = help_size(ctrl)
    _, v.top, _ = listwindow(n, to, to, page)
    :ok
end

function handle!(v::HelpView, k::Int, ctrl::Controller)
    n, page = help_size(ctrl)
    to = listmove(unmodified(k), v.top, n, page)
    to === nothing ? :pop : scroll_help!(v, to, ctrl)
end

"""The wheel scrolls it, as it scrolls every pane; a click anywhere closes it,
which is what a click outside a box means everywhere."""
function onmouse!(v::HelpView, ev::MouseEvent, ctrl::Controller)
    ev.kind === :press && return :pop
    to = listmove(ev.kind, v.top, first(help_size(ctrl)))
    to === nothing ? :ok : scroll_help!(v, to, ctrl)
end
