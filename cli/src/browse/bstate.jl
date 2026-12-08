# What the browser is looking at, and the one step of it that can be taken
# back. Everything below this file takes a `BState` and most of it mutates one.

"""One undoable local action: what it was, how to put it back, and whose it was.

The stack's scope is exactly the lowercase keys, and not by coincidence. A
capital reaches GitHub, and nothing here could take that back - so if this ever
holds one, it is the binding rule that has gone wrong, not this.

`url` is the item the action was on, so that taking it back can put the cursor
there too: an archive or a snooze moves the row out from under the cursor, and
the undo of one puts the row back wherever the sort says, which is not where
the cursor is now. Empty when there is no item to go back to.

`keys` and `redo` are `Z`'s: the fields of `url`'s block the undo puts back,
which `undo!` reads just before it does so that `redo!` can write them again,
and whatever else the action did - a bell silenced, a row added, the item
rewritten in place - which `redo!` does again before the fields go back.
Fields and not a second copy of each action: what the action wrote is in the
file when `z` is pressed, and reading it there is the one answer that cannot
drift from what the action does. Plain values only, as `get_field` reads them;
the note is multi-line and its `redo` writes it.
"""
struct Undo
    what::String
    url::String
    undo::Any            # () -> Nothing
    keys::Vector{String}
    redo::Any            # () -> Nothing
end
Undo(what::AbstractString, url::AbstractString, undo; keys = String[], redo = () -> nothing) =
    Undo(String(what), String(url), undo, String[k for k in keys], redo)
Undo(what::AbstractString, undo) = Undo(what, "", undo)

"""An undone action, with the fields its undo overwrote as they stood - what
`Z` writes back."""
struct Redo
    u::Undo
    was::Vector{Pair{String,Any}}
end

"""Where the reader was: a list, and the row in it. What `\`` and `~` step
through (`note_place!`, `step_place!`).

The list as the axes, the sort and the list search - what `orderkey` is
written from, and `key` is that string, which is how two spots are told to be
the same list. `url` is the row, `""` for the import row or an empty list. The
filters are a copy: the filter pane toggles the live ones in place.
"""
struct Spot
    filters::Filters
    sort::Symbol
    search::String
    key::String
    url::String
end

"""Where the reader was in the worktree list (`"`): which of its three lists,
and the row in it - a worktree's path, a branch's `repo:name`, `""` for the row
that makes a worktree (`spotkey`). A path and not an index, since the rows are
surveyed afresh on every open and every reload, and a worktree made since moves
every index under it."""
struct WtSpot
    mode::Symbol
    key::String
end

"""What the worktree list keeps between one `"` and the next, held by the
browser that opens it: the list it was on, the row each list was on, and
`\``'s and `~`'s stacks. Opening on the row last looked at is what makes a
pane left by `^]q` and a `"` straight after it one move, back to where you
were; opening at the top of a list of forty worktrees made it a search."""
Base.@kwdef mutable struct WtPlaces
    mode::Symbol = :worktrees
    at::Dict{Symbol,String} = Dict{Symbol,String}()
    back::Vector{WtSpot} = WtSpot[]
    fwd::Vector{WtSpot} = WtSpot[]
end

"One draft review in hand, as `mkbatch` makes it: whose, its node id, how many
comments are in it, and whether leaving the item has put the question."
const Batch = @NamedTuple{url::String, ref::String, review::String, n::Int, asked::Bool}

"""What a session of ours is tagged with, kept in the tmux server as strings:
the checkout it runs in, what it is (`shell`, `agent`, `note`), the item's ref
and url - the marks are keyed by url, and an agent's bell is a mark
(`rang_urls`) - and the branch the copy was on when the session was last
entered, which is what says the copy has since moved under it
(`item_worktree`, rule 2)."""
const SESSION_TAGS = ["worktree", "kind", "item", "url", "branch"]

"""What a session of ours is named under, `wl-...`, and listed by: one started by
hand is not this program's to list or to kill."""
const SESSION_PREFIX = "wl"

"""One of our sessions: TermIFrame's row, with `SESSION_TAGS` read into fields
of their own. `id` is the server's, which a rename does not change; `title` is
the pane's, as its child set it (`MuxRow`), which an agent names its
conversation in (`CLEARED_TITLE`). `dead` is one whose child has exited: the
pane is kept with what it said, and the session says `exited` wherever it is
drawn (`session_words`), until it is opened and closed (`q` in the pane). A
state and not a seen bit: nothing is running to come back, so nothing marks
it read and nothing has to reset it."""
struct Session
    name::String
    id::String
    command::String
    attached::Bool
    bell::Bool
    dead::Bool
    worktree::String
    kind::String
    item::String
    url::String
    branch::String
    title::String
end
Session(r::MuxRow) = Session(r.name, r.id, r.command, r.attached, r.bell, r.dead,
                             r.tags[1], r.tags[2], r.tags[3], r.tags[4], r.tags[5],
                             r.title)

"""What `claude` titles its pane when it has no conversation: as it starts, and
again on `/clear`; the first prompt retitles it with the conversation's topic
(measured, 2.1.284). So an agent titled this is `/cleared` - started or
cleared, waiting for its first prompt with nothing of its own going on. A
resumed conversation has its topic from the start, and is not."""
const CLEARED_TITLE = "\u2733 Claude Code"

"""What a session's title says, drawn: the child's own words, and `/cleared`
after an agent's that has no conversation. Empty for a pane that never set one."""
function title_words(kind::Symbol, title::AbstractString)
    isempty(title) && return row("")
    kind === :agent && title == CLEARED_TITLE &&
        return faced(title, THEME.dim) * "  /cleared"
    row(title)
end

"""What is said of a session wherever one is drawn: `exited` where its child
has gone, in the colour of something waiting on you, and then its pane's
title (`title_words`). Over anything with `dead` and `title` - a `Session` or
the worktree list's `SessionRow`."""
function session_words(s, kind::Symbol)
    words = title_words(kind, s.title)
    s.dead || return words
    faced("exited", THEME.waiting) * (isempty(words) ? row("") : " \u00b7 " * words)
end

"Every session this program owns, now: one `tmux list-panes`."
session_list() = Session[Session(r) for r in mux_list(SESSION_PREFIX, SESSION_TAGS)]

"""The browser's whole state.

Keyword-constructed, with defaults: it has more than fifty fields, and the
positional form is a place where two of them get transposed silently. `render`
mutates the scroll offsets and the geometry readings (`hdr`, `nmeta`, `caret`)
that the mouse and the terminal's cursor need, so it is pure in what it returns
but not in what it touches.
"""
Base.@kwdef mutable struct BState <: View
    items::Vector{Item} = Item[]
    title::String
    sel::Int = 1
    top::Int = 1
    listmap::Vector{Int} = Int[]  # what each drawn row of the list is: the
                                  # item's index, 0 for the import row, -1
                                  # for a rule (`list_rules`); `top` counts
                                  # drawn rows, and a click lands on one
    nodes::Vector{Node} = Node[]
    nrow::Int = 1          # cursor into the flattened rows, not into nodes:
                           # scrolling inside a long comment needs row
                           # granularity, and folding still works because every
                           # row knows which node it belongs to
    ntop::Int = 1
    focus::Symbol = :list           # :list | :detail
    mode::Symbol = :comments        # :comments | :diff | :pushed | :checks
    # What a second `p` or `d` picked for one item, for the session: the head
    # `p` compares from, `(url, sha, what)`, and the run of commits `d` shows,
    # `(url, first, last, what)` - empty for the defaults, the last look and
    # the whole pull request. Part of the loaded key (`mode_key`).
    pfrom::NTuple{3,String} = ("", "", "")
    drange::NTuple{4,String} = ("", "", "", "")
    loaded::String = ""
    place::Dict{String,NTuple{2,Int}} = Dict{String,NTuple{2,Int}}()
                           # where the reader was in each thread they have been
                           # in: a loaded key -> the `(nrow, ntop)` the pane was
                           # left at. Keyed like `loaded` and so by mode as well
                           # as by url, because a comment thread and a diff are
                           # two readings of one item and are two places to come
                           # back to. Lives as long as the browser does; coming
                           # back to a thread is the whole point of it, and a
                           # row per item visited is nothing.
    nkey::String = ""      # the key `nrow` and `ntop` are a position in. Not
                           # `loaded`: from the moment a fetch starts the cursor
                           # belongs to what is coming rather than to what is
                           # still on screen.
    status::String = ""
    pending::Union{Nothing,Task} = nothing   # in-flight fetch; the key loop
    pendkey::String = ""                     # never blocks
    quiet::Bool = false             # the fetch in flight is a background
                                    # re-read: what is on screen stays there
    loadedat::Float64 = 0.0         # when what the pane shows was read from
                                    # GitHub or git - a cached copy's write
                                    # time, not when it went up. 0 for nothing
    reloadfailed::Bool = false      # the quiet re-read of it did not land
    refreshkey::String = ""         # the loaded key a stale entry wants re-read,
    refreshat::Float64 = 0.0        # and the second it becomes due
    metastale::Bool = false         # the metadata on screen came from an old
                                    # entry and wants re-reading at the same
                                    # second, quietly, under what is shown
    selurl::String = ""             # the item the cursor has been on since
    selat::Float64 = 0.0            # `selat`: what the two debounces measure
    heldat::Float64 = 0.0           # the `selat` a wake has been armed for, so
                                    # a held load arms one timer and not one
                                    # per keystroke while it waits
    all::Vector{Item}               # unfiltered
    filters::Filters = DEFAULT_FILTERS()   # what the browser opens on: what
                                    # moved, awake and open. Bare, because that
                                    # is the one `show` box a filter has when it
                                    # has been asked nothing - `c` goes here too
    back::Vector{Spot} = Spot[]     # where the reader has been, newest last:
                                    # `\`` steps back through it, and `~`
                                    # forward through `fwd`; `z` is for actions
                                    # rather than for looking. See `note_place!`
    fwd::Vector{Spot} = Spot[]
    wtplaces::WtPlaces = WtPlaces() # where `"` was, for the next `"` to open on
    here::Union{Nothing,Spot} = nothing   # the spot as the last settle saw it,
    hereat::Float64 = 0.0           # since when, and whether it was arrived at
    herejump::Bool = false          # by a jump - which is kept on leaving it
    jumped::Bool = false            # whatever the dwell. `jumped` is the move
                                    # being made now, set by the jump, taken by
                                    # the next settle
    guest::String = ""              # a row a jump went to that the filters
                                    # hide - or one that facts arriving hid
                                    # under the cursor - shown where the sort
                                    # puts it until the list is asked for
                                    # again; one slot, the way `here` is. See
                                    # `refilter!`
    lanes::Vector{String} = String[]
    repos::Vector{String} = String[]
    pinned::Vector{String} = String[]    # `[filters] pinned_repos`, as written:
                                         # a repo, or `owner/*`
    polled::Union{Nothing,Tuple{Vector{String},Vector{String}}} = nothing
                                         # `[events] repos`: the repos named and
                                         # the owners globbed, which `foreign`
                                         # and the first-run banner read; taken
                                         # again when `fetched.json` lands, and
                                         # `nothing` until read, which is
                                         # neither
    labels::Vector{String} = String[]
    authors::Vector{String} = String[]   # the two predicates, then every login
                                         # that appears, alphabetically
    sort::Symbol = :moved           # how the list is ordered; see `SORTS`
    orderkey::String = ""           # what `items` is a list of - the filters,
                                    # the sort, the list search - as of the
                                    # last refilter; the order is held while
                                    # it stands and sorted afresh when it
                                    # changes. See `refilter!`
    touched::Dict{String,String} = Dict{String,String}()   # the interaction
                                    # clock, read when something changes rather
                                    # than per frame
    done::Dict{String,String} = Dict{String,String}()      # url -> what it has
                                    # been seen up to: the seen bit over the
                                    # whole corpus, read by `seen_of`, which is
                                    # the one answer to "is it unread" - the
                                    # list, the bold, the metadata line and
                                    # `e` all ask it. There used to be a second
                                    # answer beside it, the poll's own set of
                                    # what moved, kept in step by hand at every
                                    # key that wrote a stamp; gone 2026-09-14
    archived::Dict{String,String} = Dict{String,String}()  # url -> when it was
                                    # filed away: read, and held out of every
                                    # view that does not ask for the filed
    sources::Dict{String,String} = Dict{String,String}()   # source label -> the
                                    # day it was named: the floor a row with no
                                    # stamp is done up to; see `seen_of`
    snoozes::Dict{String,String} = Dict{String,String}()   # url -> the wake of
                                    # the last snooze put on it, kept after it;
                                    # the pane says what brought the row back
    wakes::Dict{String,String} = Dict{String,String}()     # url -> when its
                                    # snooze ends; `seen_of` reads it against
                                    # the clock, so a wake needs no refresh
    rang::Set{String} = Set{String}()   # urls whose agent rang with nobody
                                    # looking, off the sessions (`rang_urls`)
    rerang::Bool = false   # `watch_sessions!` saw that set change; the next
                           # wake takes the sessions again
    relisted::Union{Nothing,Vector{Session}} = nothing  # the sessions as
                           # listed when one was retitled or retagged, or came
                           # or went; the next wake shows them
    drafts::Dict{String,String} = Dict{String,String}()    # url -> when a review
                                    # was last written to on it and not sent;
                                    # the one lane GitHub cannot be asked for
    lmode::Symbol = :items          # :items | :filters
    frow::Int = 3        # the first disposition row; 1 is the reset row and 2
                         # its head
    wake::Union{Nothing,Controller} = nothing   # set by `browse`; woken when a fetch lands
    hdr::Int = 0           # rows of item title above the nodes in the detail
                           # pane; the mouse needs it to turn a screen row into
                           # an `nrow`, and only `render` knows how tall it got
    stuck::Int = 0         # the `nrow` of the hunk header pinned over the
                           # pane's top row (`stuck_header`), 0 when none: a
                           # click on that row is a click on the header
    nmeta::Int = 0         # metadata lines the pane last drew; it sizes to
                           # its content, so the heights depend on it
    metahold::Int = 0      # ...and its slot to the most it has shown at
    metaholdat::Tuple{Int,Int} = (0, 0)   # this `(w, h)`: `meta_hold!`
    caret::Union{Nothing,Tuple{Int,Int}} = nothing   # where the `/` query's
                           # cursor was last drawn, `(row, col)`; the footer
                           # row is wherever the frame's rows ran out
    diw::Int = 0           # the detail pane's inner width and page, as it was
    dpage::Int = 0         # last *drawn*. Not what `layout` would give: with a
                           # hosted pane beside it the detail gets half the
                           # screen and the full height, and every key that
                           # indexes a row - n/N, the search, page down - has to
                           # measure against the wrapping the reader is looking
                           # at rather than the one it would have had alone
    meta::Union{Nothing,Events.ItemMeta} = nothing   # `Events.itemmeta` for `metakey`
    checks::Union{Nothing,Checks} = nothing         # `check_contexts` for it
    merge::Union{Nothing,Events.MergeInfo} = nothing  # `Events.merge_state`: asked for
                           # one open pull request at a time, here, because
                           # `mergeable` is what GitHub computes lazily and the
                           # lanes do not ask for it - see `PR_FIELDS`. Its own
                           # task, since it comes back well after the reviews
                           # and the checks do and they should not wait for it
    mergepending::Union{Nothing,Task} = nothing
    bundlepending::Union{Nothing,Task} = nothing   # `fetch_bundle` for `metakey`
    bundletried::String = ""    # the url the bundle was last asked for, so a
                                # fetch that fails is not asked again every
                                # second the row stays on screen
    metakey::String = ""
    metaat::Float64 = 0.0       # `loadedat` for the metadata pane
    # The pending review, if there is one, and which item it belongs to. Held
    # rather than asked for per frame, and kept after the cursor moves away -
    # that is the whole point of it: a draft you have walked off is the one that
    # gets forgotten.
    batch::Union{Nothing,Batch} = nothing   # `mkbatch`, or nothing
    metapending::Union{Nothing,Task} = nothing
    sessions::Vector{Session} = Session[]  # live multiplexer sessions, as
                                          # of the last metadata fetch or the
                                          # last change heard since (`relisted`);
                                          # asking costs a process, and `render`
                                          # is pure
    itemcopy::String = ""  # the copy `t`/`T` would open in for the item the
                           # metadata is of (`item_place`): what `taken_in`
                           # reads the sessions against as the pane is drawn
    anchor::Int = 0        # row a drag started on
    dragging::Bool = false # a press in the thread is held: its drag is the
                           # thread's wherever the pointer goes
    edge::Int = 0          # -1 or 1 while that drag is past the top or bottom
    ticker::Union{Nothing,Timer} = nothing   # the next row of it; due once it
                           # has fired
    dragw::Int = 0         # the width the thread's rows are made at, for that row
    lastclick::Tuple{Float64,Int,Int} = (0.0, 0, 0)   # when and where the last
                           # press landed, which is all a double click is: the
                           # terminal reports two presses and says nothing about
                           # them being one gesture
    sela::Int = 0          # selected range in `nrow` coordinates; 0 for none
    selb::Int = 0
    mouse::Bool = true     # mirrors the controller, for the footer
    undos::Vector{Undo} = Undo[]   # local actions, newest last
    redos::Vector{Redo} = Redo[]   # what `z` took back, newest last, for `Z`;
                                   # emptied by the next action (`push_undo!`)
    search::String = ""    # the live query; "" when no search is running
    query::LineInput = LineInput("")   # the query's editor while it is typed;
                           # `search` is what it holds, and what is read
    searchin::Symbol = :list  # the pane it was started in, and belongs to
    lastsearch::String = ""   # the last query kept in the detail pane, which
                              # enter on an empty `/` (or up) searches again
    hidden::Int = 0        # matches inside folded nodes, counted when re-aiming
    typing::Bool = false   # is the query still being typed?
    reload::Bool = false   # something under `data/` changed and it was not us;
                           # the next wake takes the records again
    refreshsaid::String = ""   # what a refresh started from *this* window
                               # reported, so that the reload it causes can say
                               # so rather than blame somebody else
    factsat::Float64 = 0.0 # mtime of `fetched.json` as the item list was built
                           # from it, so a refresh landing is told from a note
    refreshed::String = "" # when the corpus was last fetched - `fetched_at`
                           # in the file, GitHub's time - for the title bar
    # The sources whose last poll failed, off the inbox as the item list was
    # built (`Events.failing`); the footer's standing note, read from here.
    failing::Vector{Events.Failing} = Events.Failing[]
                                   # and not from the file at every frame
end
"""The four listed axes, from the items that are in hand.

Alphabetical, like every other axis. Ordering by weight put the busiest first,
which sounds useful and is not: nobody holds a mental model of which value would
select most, so the head of the list was in an order that could not be predicted
or looked up. A name can be found by knowing its name.

Wholesale, where `note_axes!` is the same thing for one item arriving. Both
exist because both happen: an import adds one row, and a refresh landing under
an open browser replaces every one of them.
"""
function rebuild_axes!(st::BState)
    ls, as = Set{String}(), Set{String}()
    for it in st.all
        for l in it.labels
            push!(ls, l)
        end
        # Your own login is left out: `@me` is that row, and it is the better
        # one - it also carries the adopted branches, which have no author at
        # all and are yours by definition.
        (isempty(it.author) || it.author == login()) || push!(as, it.author)
    end
    st.lanes = sort(unique(it.lane for it in st.all))
    st.repos = sort(unique(it.repo for it in st.all))
    st.labels = sort(collect(ls))
    # The two predicates lead, because they are the two anybody wants and
    # neither is a name you would think to type. The logins after them are
    # alphabetical like everything else.
    st.authors = vcat([AUTHOR_ME, AUTHOR_OTHERS], sort(collect(as)))
    st
end

function BState(all::Vector{Item}, title::AbstractString)
    m = load_marks()
    st = BState(; all = collect(all), title = String(title)::String,
                  touched = field_marks(m, "touched"), archived = archived_map(),
                  wakes = wake_map(), snoozes = field_marks(m, "last_snooze"),
                  drafts = field_marks(m, "draft"), done = field_marks(m, "done"),
                  sources = source_since(),
                  factsat = mtime(fetchedfile()),
                  refreshed = String(something(fetched("fetched_at"), "")),
                  failing = Events.failing(),
                  pinned = pinned_filter_repos(),
                  polled = browser_polled())
    rebuild_axes!(st)
    refilter!(st)
    st
end
