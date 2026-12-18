"""
    Worklog

A dashboard for tracking ongoing work across every repo, sorted into lanes by
what the work actually needs next.

One module, so that the file-format quirks and the GitHub quirks live in
exactly one place. The pieces, with the includes at the foot of this file as the
index of the rest:

  * `theme.jl`   every colour the program prints, and the file under `themes/`
                 that `config.toml` names as the one to read them from
  * `gh.jl`      the one request to GitHub, over HTTP.jl, and the GraphQL
                 search lanes on it
  * `events.jl`  the activity poll, and the writes, over its REST
  * `refresh.jl` the facts the tags are made of, the wake table, and the
                 snapshot diff
  * `marks.jl`   what you have done to an item: seen, touched, snoozed, drafted
  * `forwards.jl` the ssh agent and `code` of the newest login, at paths a
                 pane can be handed once
  * `fetched.jl` one half of `data/`: everything GitHub can answer again
  * `state.jl`   the other half: the comment-preserving line editor for
                 `local.toml`, which holds every block anything here writes
  * `ui.jl`      the `Item` type, the lists it is loaded from, and the entry
                 that opens the browser on them
  * `controller.jl` the view stack that owns stdin, reading it with
                 `TermInput.readevent`, and the views it prompts with
  * `browse/`    the browser itself: filters, panes, threads, diffs, writing
  * `paneview.jl` a `TermIFrame` session drawn in a pane, with a thread beside it
  * `cli.jl`     the `wl <command>` surface

File ownership is strict, because it is what keeps the user's notes safe.
Everything but `config.toml` lives in `data/`, which is a git repository of its
own - see `datadir()`.

  | file          | owner   | lifetime                          |
  |---------------|---------|-----------------------------------|
  | `config.toml`      | you     | the shared defaults; edited by hand, only ever read |
  | `cli/claude-settings.json` | you | the hooks `T` hands `claude`; only ever read |
  | `data/config.toml` | you     | your login, theme and repos, on top of them; seeded once from `config.user.toml`, then only ever read |
  | `data/local.toml`  | both    | edited key-by-key, never rewritten, tracked |
  | `data/fetched.json`| machine | everything GitHub can answer again, ignored |

Two data files and one line between them: what can be got again from GitHub,
and what cannot. The second is what you decided about each item and what you
have done to it - it is worth a history, and it is small enough to read one.
"""
module Worklog

using Dates, Printf, SHA, Sockets, TOML
import FileWatching
import StyledStrings: Face, SimpleColor
import JSON
import HTTP
import Artifacts
using OrderedCollections
using TermIFrame
# By name, being public and not exported: the method the pane adds that knows
# where it is drawn, the box every pane is drawn in, and the rows of its right
# border a scroll bar's thumb covers.
import TermIFrame: retarget_mouse, bordered, scrollthumb
# The composer, the line prompt, the key vocabulary they bind and the
# measuring of rows of faces under all of it. `suspend` and `text` are extended
# here rather than shadowed: this program's terminal is one more thing that can
# be handed to a child, and its composer is one more thing that holds text.
using TermInput
import TermInput: suspend, text
# Public in `TermInput` and not exported: the buffer operations the views call
# on a widget's buffer, the box `help.jl` draws in, and the table every list of
# fixed columns is laid out in (`columns`).
import TermInput: settext!, curline, insertblock!, dialogbox, centred, tablerows
# And a row of faces, which is what everything here draws: an annotated string,
# faces over ranges of its text, and the cuts and the concatenation that keep
# them. Called `Styled` here, since a `Row` is the detail pane's own.
import TermInput: Row as Styled, row, rowhead, rowtail, rowlines, rowwraplines,
    rowvpad, rowrstrip, overlaid, linked
# And three reports `readevent` decodes, as patterns, which `scheme_in` and
# `modes_in` take out of a pane's undecoded input; and the question that asks
# for the second.
import TermInput: BG_QUERY, SCHEME_REPORT, BG_REPORT, FOCUS_REPORT, fence_in
# And what `enter_terminal` returns: the controller's terminal, entered while it
# runs, and where everything the program draws is written.
import TermInput: HeldTerminal
import InteractiveUtils
import Markdown
using Base64

const ROOT = normpath(joinpath(@__DIR__, "..", ".."))

"""Where the state lives, which is not where the code does.

These files stopped being ephemeral. The interaction clock, the read cursors and
the inbox are records of what you have *done*, and none of them can be
re-derived from GitHub - so they are worth a history, and it is not the code's
history. Kept together in one directory with a git repository of its own: mixed
into this one they buried the diffs that matter in the diffs that do not, and
dirtied the tree on every refresh.

`config.toml` stays beside the code. It is configuration, hand-written, and
versioned with the program that reads it - and it names nobody, so it can be.
What names you is `data/config.toml`, read on top of it; see `config()`.

Resolved lazily and not at precompile time, so `WORKLOG_DATA` can point a test
somewhere disposable without the answer having been baked into the image.
"""
const DATA_DIR = Ref("")
function datadir()
    isempty(DATA_DIR[]) || return DATA_DIR[]
    # Expanded, because a shell is not the only thing that sets this: a `~` that
    # arrives unexpanded would have `mkpath` quietly create a directory *called*
    # `~` under whatever the working directory happens to be.
    d = expanduser(get(ENV, "WORKLOG_DATA", joinpath(ROOT, "data")))
    isdir(d) || mkpath(d)
    DATA_DIR[] = d
end

"One file in the data directory."
datapath(name::AbstractString) = joinpath(datadir(), name)

include("pyjson.jl")
include("util.jl")
include("theme.jl")
include("marks.jl")
include("fetched.jl")
include("cache.jl")
include("repos.jl")
include("forwards.jl")
include("ci.jl")
include("gh.jl")
include("events.jl")
include("refresh.jl")
include("state.jl")
include("controller.jl")
include("ui.jl")
# The browser, in the order the pieces depend on each other: a type or a
# constant has to exist before the methods annotated on it are defined, and
# everything below that is a function and could go anywhere. Split because one
# file of four and a half thousand lines is a file nobody can find anything in -
# the names are the index.
include("browse/nodes.jl")        # `Node`, which the rest of this is about
include("browse/filters.jl")      # the filter and view model
include("browse/bstate.jl")       # `Undo` and `BState`
include("browse/emoji.jl")        # `:robot:`, GitHub's table of them
include("browse/markdown.jl")     # a comment body becomes styled rows
include("browse/meta.jl")         # the metadata pane
include("browse/layout.jl")       # geometry, selection, hit-testing, links
include("browse/frame.jl")        # the detail pane, and the whole frame
include("browse/content.jl")      # threads and diffs become nodes
include("browse/fetch.jl")        # what runs in the background, and who waits
include("browse/keys.jl")         # `handle_key!`
include("browse/help.jl")         # `?`
include("browse/mouse.jl")        # `onmouse!`
include("browse/search.jl")       # `/`
include("browse/history.jl")      # `\`` and `~`: where the reader has been
include("browse/writing.jl")      # comments, reviews, labels, snoozes, archive
include("browse/spelling.jl")     # the words a composer knows, to mark the rest
include("browse/checkout.jl")     # which local checkout an item's work is in
include("browse/items.jl")        # imported items and adopted branches
include("browse/sessions.jl")     # the editor, the note, and hosted programs
include("browse/checks.jl")       # CI
include("prefetch.jl")             # threads and diffs for the unread, behind a refresh
include("paneview.jl")
include("cli.jl")

# `dispatch` reaches every code path in the program, so the first call to it
# infers the whole command surface: `wl --help` cost 6s of which only 0.7s was
# loading the module. Forcing that inference into the package image at
# precompile time is the difference between a usable CLI and one you avoid.
precompile(main, (Vector{String},))
precompile(dispatch, (Vector{String}, DateTime))
precompile(refresh, (Vector{String}, DateTime))
# Spelled out, because `precompile` answers `false` for a `UnionAll` without
# saying so - under JSON3, whose objects are parameterised by the buffer they
# were read from, this line was a no-op for as long as it was there.
# `JSON.parse` answers `JSON.Object{String,Any}` for every object, nested or
# not, which is what a search result's node is.
precompile(normalize, (JSON.Object{String,Any}, String, String))
precompile(Events.poll, (Dict{String,Any}, String, DateTime))
precompile(set_fields, (String, Vector{Pair{String,Any}}, DateTime))
precompile(ui, (Vector{String}, DateTime))
# The colours, which `__init__` reads on every launch. Here and not in the
# wrapper's workload: `__init__` runs when the wrapper's build loads this
# module, before its workload, so what it compiles is already compiled by
# the time the workload would reach it and never tagged for the image - a
# twentieth of a second on every launch, by a trace. The three under
# `load_theme!` are reached through the TOML table's `Any`, so each is named.
precompile(load_theme!, (String,))
precompile(parse_face, (String,))
precompile(apply_markdown!, (Dict{Symbol,Any}, Dict{String,Any}, Vector{String}, String))
precompile(apply_code!, (Dict{Symbol,Face}, Dict{String,Any}, Vector{String}, String))

function __init__()
    # The colours, before anything can draw. Kept rather than thrown or
    # printed: a misspelt colour must not stop the dashboard, and must not go
    # unnoticed either - the role it names is drawn as nothing until the line
    # is fixed - so a command says them on stderr (`main`) and the browser
    # keeps them in the footer (`standing_note`), which nothing printed here
    # would reach: this runs before the alternate screen, and a line under it
    # is read on the way out, if at all.
    try
        append!(THEME_NOTES, load_theme!())
    catch
        # A theme is decoration. Not being able to read one is not a reason for
        # the program to refuse to start, and `THEME` is already all empty.
    end
    # `WORKLOG_TMUX` is the variable this program's own documentation tells
    # you to export: TermIFrame's default name to be told, not its business
    # to guess.
    MUX_ENV[] = "WORKLOG_TMUX"
    # A server of our own, `tmux -L wl`: an installed tmux before 3.6 and
    # the bundled one hang up on each other, so neither is let near the
    # other's (DESIGN.md, tmux).
    MUX_SOCKET[] = "wl"
end

end # module Worklog
