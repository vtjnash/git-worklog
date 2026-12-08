# The filter and view model: what is shown, in what order, and the pane that
# says so. Tag sets over one list rather than a menu of lanes.
#
# --- filters ---------------------------------------------------------------
#
# The lane menu forced one choice at a time and made you back out to change it,
# and the radio that replaced it was the same mistake in a smaller box: one
# `state` answering three unrelated questions at once, so that asking "what is
# unread" meant giving up "what is mine".
#
# Every axis here is a set. Empty restricts nothing on all of them but the
# first, which adds rather than narrows and where empty is therefore the empty
# list. What each one asks, and what the answers cost:
#
#   * **show** - what you have done with it, one value per row of three, and
#     an axis that only ever adds: a box brings its kind of row in beside the
#     others and takes none away. Empty is therefore the empty list, and the
#     box on when nothing has been asked is the first:
#       - **not done** - the done stamp against `moved_at` and against the
#         snooze's wake time says it moved since, and **nothing overrides
#         it**: an item that moves is unread again whether it is snoozed,
#         yours or a stranger's. A review request, a mention and a reply all
#         land here, which is why none of them needs a lane.
#       - **done** - the stamp is at or past the last movement.
#       - **filed away** - your decision, and the only thing here GitHub cannot
#         see. A mark, `x` writes it, and it wins over the stamp: a filed row
#         is filed whether or not it has moved since, and held out of every
#         view that does not name this box - which is what lets the backlog
#         leave it out.
#     There was a fourth, **snoozed**, and it was not a disposition: a snoozed
#     item is a done one with a wake time, so it is a tag now.
#   * **state** - GitHub's `OPEN` against `CLOSED`/`MERGED`, two boxes, both
#     on when nothing has been asked: a closed thing that moved is news. A
#     view that wants the open work alone names `state = ["open"]`. The two
#     axes are asked separately and a row has to pass both, which is what
#     makes each box's count a plain total against the other rather than a
#     delta that moved as its neighbours were toggled - `closed` used to be a
#     box on the `show` axis that a closed row needed *as well as* its own.
#   * **tag** - the things worth asking that are not any of the above, and
#     several can be true of one row: a question waiting on you (`reply
#     owed`), a review you were asked for (`review owed`), a pull request that
#     wants edits (`needs edits`), is waiting on a button (`ready`) or on CI
#     after an approval (`approved`), work that has gone quiet (`second
#     look`), work you have acted on (`touched`),
#     words you have written and not sent (`drafts`), and work you put down
#     for a while (`snoozed`).
#   * **kind**, **lane**, **repo**, **label**, **author** - facts on the row.
#     `lane` is which search claimed it, and it stands where `bucket` did.
#     The last three are long and say no as well as yes: a value is `[+]`,
#     which brings its rows like a box, `[-]`, which keeps them out whatever
#     else brings them, or `[ ]`, which says nothing. See `AXIS_TRI`.
#
# What is *not* here any more: `active`, `backlog`, `mine` and `bucket`. `mine`
# was the author axis written twice. `active` and `backlog` were one fact
# wearing a state's clothes - which lane fetched the row - and the answer to
# "how do I stop seeing the pile" is now the same as the answer for everything
# else: dismiss it, one item at a time, recorded and undoable. That is the one
# thing this program knows that GitHub does not. `bucket` was one word per row
# from a cascade of rules, first to answer wins, and the cascade is what lost
# the question somebody put to you on a thread that then closed - `done`
# answered first. Every rule in it was a fact the row carries, and a fact can
# be a tag; tags compose and a bucket could not. The one thing it gave that
# the tags do not is a single word for a row, and nothing was reading it.

"""What to show: three boxes, one per disposition, and the first is the
dashboard.

One axis, and it only ever adds - checking a box brings a kind of row *in
beside* whatever is already there, and no box takes another one's rows away.
Every row has exactly one of the three values (`disp_of`), so a box's count is
its rows and nothing else's. `not done` is the unfiled work that moved since
you looked, which is what this program is for, and it is on when nothing has
been asked: `c`, a fresh `Filters` and a view that names no `show` all leave it
checked, so the screen cannot be emptied by accident. Unchecking it is how the
other two are asked for *alone* - the filed work on its own rather than beside
today's. Unchecking every box is an empty list: an empty set of things to show
is no things, which is the honest reading of an axis that adds rather than
narrows.

Open against closed is a second axis, `STATE`, asked of the same row on its
own: the dashboard is not-done rows open *or* closed, since a closed item that
moved - your pull request merged, a closed issue somebody commented on, a
mention on a thread that was settled years ago - is unread like anything else,
and the backlog is not-done and done rows, open only, because a closed thing
is news and not work. Until 2026-09-21 `closed` was a fourth box on this axis
that a closed row needed *as well as* its own, and `base` was one cell - not
done *and* open - so two of the four boxes meant something different from the
other two, and the number beside each was a delta that moved as its
neighbours were toggled.

`filed` wins over the stamp - see `disp_of`. "Show me what I put down for
now" is a different question from "show me what I gave up on", and it is the
`snoozed` tag over the `done` box rather than a box of its own: a snooze is a
done mark with a wake time, and the wake is a reason to be unread again, not a
place to be.

The readings the values come from are `seen_of`, `filed_of` and `over_of` -
what is here is the control over them, not the facts.

The mark is *done*, the GitHub inbox's and Gmail's word for a thread put
away that comes back when it moves; *unread* stays the word for the fact -
an item moved since your mark: the bold row, `why  unread:`, `wl unread` -
and in this program those are the same two states. The TOML keys follow the
labels, and so does the stamp in `local.toml`, `done`, and `wl done`.
"""
const NOT_DONE = Symbol("not-done")
const SHOW = [(NOT_DONE, "not done"), (:done, "done"), (:filed, "filed away")]

"The other axis a row is in or out on: open, or closed and merged. See `SHOW`."
const STATE = [(:open, "open"), (:closed, "closed or merged")]

"""The boxes that are on when nothing has been asked; see `isdefault` and `c`.

Not done, open or closed - the dashboard is the unfiled work that moved,
whatever its state - and not the open half alone, which is the floor the
backlog stands on; see `SHOW`.

Compared against, never pushed into - the `Filters` default below writes the
sets out again rather than naming these, because a shared mutable default would
make one item's `show` every item's.
"""
const SHOW_DEFAULT = Set([NOT_DONE])
const STATE_DEFAULT = Set([:open, :closed])

"""The questions that are not an axis of their own.

Each is a mark or a derivation rather than a field: `reply`, `review`, `edits`,
`ready` and `second` are worked out every refresh - from a mention, a request,
a verdict, and silence - and `touched`, `drafts` and `snoozed` are rows in
`local.toml`. Unlike the axes above an item can carry several at once, so
these behave like labels - any of the ones you pick brings the row.

The first five were the bucket, and are tags on purpose. A bucket is one
answer per row and a closed row's answer is `done`, so "somebody asked you
something on this" was lost the moment the thread closed. A tag is a fact
beside the others, and over the default `show` it is exactly the list the
`unanswered` view is: unread, reply owed, open or closed. The others are the
same shape: `review` is a request you have not answered, `edits` is a verdict
or a red run on a pull request, `ready` is approved and green, and a view
names whichever it means beside whichever author it means. `approved` is the other half of an approval:
approved and not green yet, so it and `ready` are two lists and not one inside
the other.

`mentioned` is the wide one `reply` is carved out of: named, ever, however
long ago and whoever spoke last - a latch on the row, not the notification's
reason, which moves on with the next comment; see `Events.mention_words`.

`snoozed` is a wake time that has not come yet. One that has is not a tag any
more, it is the item being unread - see `seen_of`.
"""
const TAGS = [(:reply, "reply owed"), (:mentioned, "mentioned"),
              (:review, "review owed"), (:edits, "needs edits"),
              (:ready, "ready to merge"), (:approved, "approved, CI not green"),
              # "Second look" is the rule's name and the views' too: "waiting
              # on me" and "waiting on them" were the views' names until
              # 2026-10-01, and nobody reading the list found the rule under
              # them. The label says what the rule finds.
              (:second, "second look — gone quiet"),
              (:touched, "touched"), (:drafts, "drafts"), (:snoozed, "snoozed")]

"""How the list is ordered. Its own control, deliberately.

Sorting is orthogonal to all three filter axes - any order makes sense over any
selection - so it does not belong inside `Filters`, where it would multiply the
axes instead of sitting beside them. `w` cycles it.

Four orders, and each is the one of the three views it was made for; see
`lane_sort` for which selection implies which.

`:moved` is the movement alone - `moved_of`, the time the row shows and the seen
axis reads - and the firehose's order: what somebody else did most recently is
at the top, and nothing you did yourself lifts a row. It is the default, and
the order the browser opens in.

`:latest` is the later of that and your own last interaction, which is the
order your work reads in: something you answered this morning belongs above
something that moved yesterday, and the reverse too. `:touched` is your clock
alone, with GitHub's standing in where it is empty - what you last dealt with,
which is what the `touched` selection is asking.

`:name` is the url order, descending: owner, then project, then number - the
backlog's order. That is what `facts.json` is written in - it is sorted by key,
and the key is the url - so it keeps the grouping the file has, everything from
one repo together, and reads from the newest of each rather than from two
thousand rows ago. The number is taken as a number and not as the digits it is
spelled with; see `urlkey`.

The two that read the interaction clock tie over a batch of imports, which one
`at` stamped together; a tie on any clock falls through to the url order, so a
batch reads the way the backlog does rather than the way the sort left it.
"""
const SORTS = [(:moved, "by when it moved"),
               (:latest, "by when anything last happened"),
               (:touched, "by when you last acted"),
               (:name, "by url, newest first")]

"""Pull request, draft, branch, issue or notice - the fourth checkbox axis.

A row has one of the five (`kind_of`), and an empty set restricts nothing,
as on `lane` and the rest. It was a radio of three with `any` for a fourth
button, on the argument that the values were exhausted and mutually exclusive,
so a set of them would only ever hold one thing or say nothing. Taking the
drafts out of `pr` (2026-10-14) ended that: a draft is a pull request that is
not ready, and "every pull request" is now two boxes, which a view - my work,
drafts included - has to be able to name together. `Item.is_pr` and
`Item.draft` were already there and every lane carries every kind, which is
what made "issues only" impossible to ask for and obvious to want. A notice -
a notification that is neither - is the fourth, and not an issue. An adopted
branch is the fifth (2026-10-22): it is not a pull request, `is_pr` being
what `C`, `A` and `M` refuse on, and read as an issue for want of a kind it
was left out of my work, whose whole claim is the work that has a branch.
"""
const KINDS = [(:pr, "pull requests"), (:draft, "draft pull requests"),
               (:branch, "branches"), (:issue, "issues"), (:notice, "notices")]

"""The order a selection opens in, where it implies one.

Each order is the one of the three views it was made for, and the rule reads
the axis that makes the view what it is - so the order follows a selection
made by hand as well as the view, and a view names `sort` only to say
something this table would not.

`touched` alone *is* the interaction clock - membership in it is having acted on
something - so the clock is the order it means, and arriving in it sorted by
anything else asks the reader to press `w` to see the thing they came for.

Your own work is the author axis naming you, and it reads by the later of the
two clocks: what you did to it counts for as much as what happened to it.

The backlog is the open list with the done ones beside it and nothing else -
`show` exactly not done and done, `state` open, no tag - and it is a standing
list rather than news, so it reads in the order the file is written in, by url.

Everything else is what moved, newest first, which is the order an inbox has
and the answer use gave to the question this table used to leave open.
"""
lane_sort(f) = f.tags == Set([:touched]) ? :touched :
               AUTHOR_ME in f.authors ? :latest :
               f.show == Set([NOT_DONE, :done]) && f.state == Set([:open]) &&
                   isempty(f.tags) ? :name : :moved

# Whose it is, as two values of the author axis that are not logins.
#
# `mine` answers half of the question - your own open pull requests - and nothing
# answered the other half, which is the more common one: somebody else's work
# that is in front of you. So the axis carries two members that are predicates
# rather than names. They are OR-ed with any logins picked beside them, like
# every other value in an axis, and `@` cannot begin a GitHub login, so neither
# can collide with one.
const AUTHOR_ME = "@me"
const AUTHOR_OTHERS = "@anyone-else"

Base.@kwdef mutable struct Filters
    show::Set{Symbol} = Set([NOT_DONE])    # which kinds of row to show, of the
                                           # three there are; not done is the
                                           # dashboard and is what an unasked
                                           # question answers. Empty shows
                                           # nothing. Written out rather than
                                           # `SHOW_DEFAULT`, which would be one
                                           # set shared by every filter. `SHOW`
    state::Set{Symbol} = Set([:open, :closed]) # and of the two states; both,
                                           # unasked. Empty shows nothing. `STATE`
    tags::Set{Symbol} = Set{Symbol}()      # empty means no restriction; `TAGS`
    lanes::Set{String} = Set{String}()     # empty means every lane
    repos::Set{String} = Set{String}()     # empty means every repo
    labels::Set{String} = Set{String}()    # empty means every label
    kind::Set{Symbol} = Set{Symbol}()      # empty means every kind; `KINDS`
    authors::Set{String} = Set{String}()   # empty means anybody; @me and
                                           # @anyone-else are values here as
                                           # well as logins
    # And what the three long axes keep out: a row carrying any of these is
    # not listed, whatever the sets above bring. Empty keeps nothing out.
    # `AXIS_TRI`
    not_repos::Set{String} = Set{String}()
    not_labels::Set{String} = Set{String}()
    not_authors::Set{String} = Set{String}() # @me and @anyone-else here too
end

"""What the browser opens on: the notifications, unfiled, open or closed.

Unread is what moved since you looked at it, whoever moved it - a review
request, a mention, a reply, a push, a merge - which is the one list that is
about *today*. Awake because "I do not want to see this" is a decision you made
and honouring it by default is the whole of what it means.

A bare `Filters`, because `show` defaults to the not-done box and `state` to
both of its: this list is what the program is, so it is what a filter says when
it has been asked nothing. `c` clears the filters *to* it, the other two `SHOW`
boxes are how the rest of the corpus comes back, and unchecking not done itself
is how one of them is asked for alone.
"""
DEFAULT_FILTERS() = Filters()

"""Every row there is: every box on, on both axes.

The corpus, which used to be what a bare `Filters` meant, and which one view
offers by name. The two jumps that cleared the filters to it - by number, and
to the item a worktree belongs to - bring their row as the guest instead
(`refilter!`).
"""
everything() = Filters(show = Set(k for (k, _) in SHOW))

"""Is anything asked of this filter at all?

Asked of the value rather than tracked, so it stays true however the filter got
here: a view, a picker, `\`` going back, or every checkbox toggled off one at a
time all reach the same place, and the row that offers to clear it should say
so in all four.

`c` clears to where the browser opens rather than to the corpus: every axis
empty, `show` back to the not-done box and `state` to both, which is what an
unasked question answers here. `\`` is the way back to what you had, and the
other two `SHOW` boxes are the way back out to the corpus.
"""
isdefault(f::Filters) =
    f.show == SHOW_DEFAULT && f.state == STATE_DEFAULT && isempty(f.tags) &&
    isempty(f.kind) && isempty(f.lanes) && isempty(f.repos) &&
    isempty(f.labels) && isempty(f.authors) && isempty(f.not_repos) &&
    isempty(f.not_labels) && isempty(f.not_authors)

"One empty map, shared, for every caller that has no marks to hand."
const EMPTY_TOUCHED = Dict{String,String}()
"And one empty set, for a caller with no sessions to ask."
const EMPTY_RANG = Set{String}()

"""What is recorded about the items on screen, as one argument.

The marks the filters ask of every row. They travelled as four and then five
positional arguments with defaults, which is a list that grows every time the
model learns something and is wrong the moment one caller passes them in the
other order.

References, not copies - `BState` owns the maps and re-reads them whenever
something changes; this is a way of naming all of them at once, made per
`refilter!` and thrown away with it.
"""
Base.@kwdef struct Marks
    done::Dict{String,String} = EMPTY_TOUCHED
    sources::Dict{String,String} = EMPTY_TOUCHED   # source label -> the day it was
                                                    # named: the floor a row with no
                                                    # stamp is done up to; see `seen_of`
    touched::Dict{String,String} = EMPTY_TOUCHED
    archived::Dict{String,String} = EMPTY_TOUCHED
    drafts::Dict{String,String} = EMPTY_TOUCHED
    wake::Dict{String,String} = EMPTY_TOUCHED   # url -> when its snooze ends
    now::String = stamp(utcnow())   # the instant the wakes are read against,
                                    # one per `refilter!` so a list is not
                                    # half-woken across its own rows
    rang::Set{String} = EMPTY_RANG  # urls whose agent rang with nobody
                                    # looking: tmux's bell, `rang_urls`
end
Marks(st, at::DateTime = utcnow()) =
    Marks(st.done, st.sources, st.touched, st.archived, st.drafts, st.wakes, stamp(at),
          st.rang)

"""Has this item changed since you last looked at it?

    seen_of(it, marks) -> :unread | :done

The done stamp against `moved_at`, and **nothing overrides it**. Not a snooze,
not a filing, not whose it is: movement makes a thing unread, because unread is
not a claim about wanting to see something - it is a claim about whether it has
changed since you last did.

**`moved_at` and not `updated`.** GitHub's own timestamp does not move when a
check run finishes and does move when somebody relabels a pull request, so it
misses the thing you asked to be told about and reports things you did not.
`moved_at` is when the refresh last saw a change *at this item's tracking
level* - so your own pull request turning red is unread and a stranger's is
not, which is what `track` is for and what it did not used to reach. An item no
refresh has seen - a row the activity poll alone knows about - has no
wake table to compare, and there `updated` is the only answer anybody has.
`moved_of` is that rule, and it is the rule every mark stamps by, so what is
compared here is what `e`, `s`, `x` and `wl done` wrote.

**And a snooze is a second reason, beside the table.** A snooze is a wake
time; once it has passed it is as if the item moved then, and it is unread
until you read it again. Asked of the clock here, per frame, rather than
decided by a refresh and carried on the item: waking needs no write and no
arbiter, so two browsers on one dashboard cannot disagree about it, and a
snooze that runs out at lunch is back before the next `wl refresh`. It used to
be the refresh's alone to decide, because the old snooze *armed* against a
hash and wrote `WOKE` when it differed - a decision that had to be recorded
exactly once. A time needs nothing recorded.

**And an agent that stopped on it is a third.** The agent in its `T` pane
rings as its turn ends or as it asks, and tmux keeps the bell while nobody is
attached (`rang_urls`). That is a seen bit already - looking clears it - so it
is read as one: unread while it stands, whatever the stamp says, since it has
no time to compare and needs none. Every mark clears it (`agent_seen!`), for
the reason the woken snooze taught: a reason left standing beside the stamp
would keep the row unread whatever was pressed.

**A notice is unread, and nothing else.** Its block in `local.toml` is the
seen bit - it stands until the notice is dismissed, and then there is no
item to ask about - so no stamp, floor, wake or bell is read for one.

No stamp at all reads against the floor - the day the row's source was named,
`floor_of` - and as unread only where there is none, which is what "never been
in front of you" means. It used to be a third value, `unseen`, on the theory
that the firehose browse wanted it: it does not. What takes something out of
that pile is dismissing it, and what an item you have never opened has in
common with one that moved this morning is exactly that you have not seen what
it says now.

Computed rather than stored. On `Item` it would be derived state that goes stale
the moment `e` is pressed - `Item` is immutable and rebuilt by the refresh - so
the browser would have to rewrite every row it touched.
"""
function seen_of(it::Item, m::Marks = Marks())
    # A notice's seen bit is its block: while there is an item for it, the
    # block stands, and it is unread. Nothing stamps one.
    isnotice(it) && return :unread
    it.url in m.rang && return :unread
    at = get(m.done, it.url, nothing)
    # Nothing said about it: it is done up to the day its source was named,
    # whatever the lane - day zero reads zero - and unread if the source has
    # no block. An empty stamp is something said - unread - and is earlier
    # than any movement below.
    at === nothing && (at = floor_of(it, m.sources))
    # Opened by you, and moved by nobody since: you have seen it, having
    # written it, whatever the floor or its absence says. `done = ""` still
    # says unread, and the wake and the bell still count.
    opened = it.moved_by == "opened"
    at === nothing && !opened && return :unread
    opened && at == "" && return :unread
    at = something(at, "")
    # An item with no movement on record is a synthetic one - an adopted
    # branch, an import no refresh has caught up with - and a stamp on it is
    # the only thing anybody has said about whether it has been seen.
    moved = opened ? "" : something(moved_of(it), "")
    wake = get(m.wake, it.url, nothing)
    wake !== nothing && wake <= m.now && wake > moved && (moved = wake)
    at < moved ? :unread : :done
end

"""Have you filed this away?

    filed_of(it, marks) -> Bool

The `archived` mark. Filed is read - `x` stamps both - with one difference:
a read item that moves comes back on its own, and a filed one that moves is
unread too but comes back only when the `filed` box is on. That difference is
the whole reason it is a mark of its own and not a done stamp: it is what
lets the backlog - read work and unread work together - leave out the work you
gave up on.
"""
filed_of(it::Item, m::Marks = Marks()) = haskey(m.archived, it.url)

"""Is its snooze still running?

    asleep(it, marks) -> Bool

A wake time that has not come. Once it has, the item is unread rather than
asleep, and this is false.
"""
function asleep(it::Item, m::Marks = Marks())
    wake = get(m.wake, it.url, nothing)
    wake !== nothing && wake > m.now
end

"""Is it finished? Empty reads as open, which is what a synthetic item is.

A notice is `closed`: what this axis answers is "is it open work", and a
release or a CI run that notified is news and not work - in the firehose,
which has both states, and out of the backlog, which is open only."""
over_of(it::Item) = (isnotice(it) || it.state == "CLOSED" || it.state == "MERGED") ?
                    :closed : :open

"""The tags an item carries, of the ten there are.

Unlike the axes, several can be true at once, so this answers with a set and the
axis behaves like labels: any tag you pick brings the row.
"""
function tags_of(it::Item, m::Marks = Marks())
    out = Symbol[]
    isempty(it.reply) || push!(out, :reply)
    isempty(it.mentioned) || push!(out, :mentioned)
    isempty(it.review) || push!(out, :review)
    isempty(it.edits) || push!(out, :edits)
    isempty(it.ready) || push!(out, :ready)
    isempty(it.approved) || push!(out, :approved)
    isempty(it.secondlook) || push!(out, :second)
    haskey(m.touched, it.url) && push!(out, :touched)
    haskey(m.drafts, it.url) && push!(out, :drafts)
    asleep(it, m) && push!(out, :snoozed)
    out
end

"""Which `SHOW` box a row is under: filed wins, else the stamp.

    disp_of(seen, filed) -> :not-done | :done | :filed

Filing stamps done - see `archive!` - so a `filed` box that also asked the
stamp would have shown nothing at all, and the reader would have had a control
that did not work rather than a list. What you filed is what you filed, moved
since or not; the done stamp is how the *pile* gets shorter, and the filed mark
is how the backlog gets shorter without the pile changing. So a filed row is
under `filed` whatever its stamp says, and the other two boxes are asked of
unfiled rows only.
"""
disp_of(sn::Symbol, fd::Bool) = fd ? :filed : sn === :unread ? NOT_DONE : :done

"""Is a row in, on the two disposition axes?

    show_ok(show, state, seen, filed, over) -> Bool

Two memberships: the row's `SHOW` value is checked, and its `STATE` value is.
Each axis is a set of the values it lets through and a row has exactly one
value on each, so adding a box can only ever bring rows in, and `axis_counts`
relies on that: the number beside a box is its rows that pass the *other*
axis, the same number whether it is on or off. Unchecking every box on either
axis shows nothing, and that is the honest reading of it rather than a case to
special-case.
"""
show_ok(show::Set{Symbol}, state::Set{Symbol}, sn::Symbol, fd::Bool, ov::Symbol) =
    disp_of(sn, fd) in show && ov in state

"The same, asked of an item."
shown(f::Filters, it::Item, m::Marks = Marks()) =
    show_ok(f.show, f.state, seen_of(it, m), filed_of(it, m), over_of(it))

"""The timestamp a sorted list is ordered by, under one of three readings of
when.

`:moved` is the movement, `moved_of`, and nothing of yours: *when did somebody
else last do something here*. `:touched` is your own last interaction if there is one and the remote
time only otherwise: *when did I last deal with this*. `:latest` is the later of
the two, *when did anything happen to this* - the order notification mail would
have arrived in, with your own work folded into it.

They differ exactly where both exist. An item you touched in March that somebody
commented on this morning sorts to March under `:touched` and to this morning
under the other two; one you answered this morning that last moved in March
sorts to March under `:moved` and to this morning under the other two. None is
righter than another - a to-do list wants the first, a firehose the second, and
your own work the third - and the same key gives all three rather than choosing
on the user's behalf.

One key rather than two groups, under any reading. A branch nothing has been
done to but that was committed to this morning belongs above a pull request last
touched in March, and splitting the list into touched-then-untouched would bury
it.

**The movement is the one the row shows**, and never a clock of its own. It
was one - the head commit, else the last comment, else `updated` - which is
a precedence and not a latest, so a pull request sorted by its last push
whatever was said after: GPUCompiler.jl#272, closed with a comment yesterday,
read `moved 1d ago` and sorted under a head from 2021. An adopted branch has
no movement on record and is dated by its tip.
"""
function sortkey(it::Item, touched::Dict{String,String}, order::Symbol = :touched)
    moved = something(moved_of(it), it.head_at)
    order === :moved && return moved
    t = get(touched, it.url, "")
    order === :latest && return max(t, moved)
    isempty(t) ? moved : t
end

"""What a url is made of: owner, project, number - and the url itself, so the
order is total.

The url order wants the three separately rather than as the string they are
written into. A url sorts as text, and text puts `#6661` above `#62836` because
it compares a character at a time; the number is a number, and taking it as one
is the whole of the fix. The first two keep the grouping that made url order
worth having - everything from one repo together, and one owner's repos
together - and the third stops lying about which of them is newer.

Not stored on the item, and not split into `facts.json` either: the row already
carries `repo` and `number`, so an owner and a project beside them would be the
same fact written twice, and a field only a refresh can fill in is one that is
missing from every snapshot written before it.

The url is last, and it is there for one class of item only. GitHub numbers
issues and pull requests from a single sequence per repository, so the first
three already tell any two of *those* apart. An adopted branch has no number at
all - every one in a repo is `0` - so they tie on all three, and the order two
of them come out in should not depend on which the file happened to hold first.
`it.branch` would separate them equally well, since a `local:` url is built from
the repo and the branch; the url is what the rest of this program keys on, so
totality is true of it by construction rather than by an argument about branches.
"""
function urlkey(it::Item)
    parts = split(it.repo, '/'; limit = 2)
    (String(first(parts)), length(parts) > 1 ? String(parts[2]) : "",
     it.number, it.url)
end

"""Newest first, with the url order under every clock.

All four orders are newest-first; they differ in what "newest" is. `:name` is
the url alone, which is the order `facts.json` is written in - by owner, project
and number - read from the top instead of from two thousand rows ago. The other
three are a timestamp, and a tie on it - a batch of imports, stamped together
with the one `at` the import ran under; a run of untimed rows - is broken by
the url the same way, so two items that agree on when read in a known order
rather than in whichever one the sort happened to leave them."""
sortitems(items, mode::Symbol, touched::Dict{String,String}) =
    mode === :name ? sort(items; by = urlkey, rev = true) :
    sort(items; by = it -> (sortkey(it, touched, mode), urlkey(it)), rev = true)

"""Which of the kinds a row is: an adopted branch, with no pull request yet
and so no `is_pr` to read; a notice; a draft pull request; a pull request
that is not one; or an issue."""
kind_of(it::Item) = islocal(it) ? :branch : isnotice(it) ? :notice :
                    it.is_pr ? (it.draft ? :draft : :pr) : :issue

"Is the row's kind one of those asked for, with the empty set restricting nothing."
kind_ok(kinds::Set{Symbol}, it::Item) = isempty(kinds) || kind_of(it) in kinds

"""Whose it is. An empty set restricts nothing, as on every other axis.

`@me` is author **or assignee**, which is the whole of what makes an item yours
to finish. Being asked to review something, or being named in a thread, is what
makes it *unread* - somebody wants something from you, and that is a question
the attention axis answers - and it does not put the item in your pile.

An adopted branch has no author and is therefore yours: it is in this dashboard
because you claimed it, and nobody else wrote it.
"""
function author_ok(authors::Set{String}, it::Item)
    isempty(authors) && return true
    mine = it.author == login() || login() in it.assignees ||
           (isempty(it.author) && islocal(it))
    (mine && AUTHOR_ME in authors) && return true
    (!mine && AUTHOR_OTHERS in authors) && return true
    it.author in authors
end

"""Does the row answer to any of `authors`? `author_ok` without its empty set
restricting nothing - the question an exclusion asks, where empty keeps
nothing out."""
author_hit(authors::Set{String}, it::Item) = !isempty(authors) && author_ok(authors, it)

"""The values of the author axis a row answers to: its login, and whichever
of `@me` and `@anyone-else` it is. `author_ok` is whether any of them is in
the set."""
author_vals(it::Item) =
    (it.author, author_ok(Set([AUTHOR_ME]), it) ? AUTHOR_ME : AUTHOR_OTHERS)

"""Is this row in the list?

An empty set restricts nothing on every axis but `show`, which adds rather than
narrows and where empty is therefore nothing at all. A bare filter has the base
box alone, which is the list the browser opens on.
"""
function matches(f::Filters, it::Item, m::Marks = Marks())
    shown(f, it, m) || return false
    isempty(f.tags) || any(in(f.tags), tags_of(it, m)) || return false
    kind_ok(f.kind, it) || return false
    author_ok(f.authors, it) || return false
    isempty(f.lanes) || it.lane in f.lanes || return false
    isempty(f.repos)   || it.repo in f.repos     || return false
    isempty(f.labels)  || any(in(f.labels), it.labels) || return false
    # What is kept out is asked last and wins: a `[-]` is a row you do not
    # want, and no `[+]` on the same axis or another brings it back.
    author_hit(f.not_authors, it) && return false
    it.repo in f.not_repos && return false
    any(in(f.not_labels), it.labels) && return false
    true
end

"""
    axis_counts(st) -> (; shows, states, tags, kinds, lanes, repos, labels, authors)

How many items each filter value would select, in one pass over the items.

Every count is against the *other* axes only - a category shows what selecting
it would add, not a total that ignores the rest of the filter - so there is one
predicate per axis over the same item, eight of them, and computing them together
is what makes this one pass instead of one per row. It was a pass per row: 93 rows
over 2050 items came to 190,650 `matches` calls per build and two builds per
keystroke, which made the filter pane the only part of the UI with visible lag -
128ms a frame against 0.7ms for the item list.

`shows` and `states` are tallies like the rest, since a row has one value on
each: the number beside a box is its rows that pass every other axis, which is
what checking it would bring or unchecking it would take - the same number
either way. They were not, while closed was a box on `show` that a closed row
needed as well as its own: each box was then worth a with-minus-without.
"""
function axis_counts(st)
    f, m = st.filters, Marks(st)
    shows = Dict{Symbol,Int}(); states = Dict{Symbol,Int}(); tagn = Dict{Symbol,Int}()
    kinds = Dict{Symbol,Int}(); lanes = Dict{String,Int}()
    repos = Dict{String,Int}(); labels = Dict{String,Int}()
    authors = Dict{String,Int}()
    bump!(d, k) = d[k] = get(d, k, 0) + 1
    for it in st.all
        sn, sl, ov, tg = seen_of(it, m), filed_of(it, m), over_of(it), tags_of(it, m)
        dp = disp_of(sn, sl)
        # Every axis, answered once, in the order the pane draws them.
        ok = (dp in f.show, ov in f.state,
              isempty(f.tags) || any(in(f.tags), tg),
              kind_ok(f.kind, it),
              author_ok(f.authors, it) && !author_hit(f.not_authors, it),
              isempty(f.lanes) || it.lane in f.lanes,
              (isempty(f.repos) || it.repo in f.repos) && !(it.repo in f.not_repos),
              (isempty(f.labels) || any(in(f.labels), it.labels)) &&
                  !any(in(f.not_labels), it.labels))
        # Each count is against the *other* axes only, so a value shows what
        # picking it would bring rather than a total that ignores the rest of
        # the filter. Which is: this row already passes everything except
        # possibly the axis being counted - one subtraction rather than a pass
        # per axis per row.
        nfail = count(!, ok)
        others(i) = nfail == 0 || (nfail == 1 && !ok[i])
        others(1) && bump!(shows, dp)
        others(2) && bump!(states, ov)
        if others(3)
            for t in tg
                bump!(tagn, t)
            end
        end
        others(4) && bump!(kinds, kind_of(it))
        # One item counts towards its own author *and* towards whichever of
        # the two predicates it answers, since picking either would bring it.
        others(5) && bump_tri!(authors, author_vals(it), f.not_authors)
        others(6) && bump!(lanes, it.lane)
        others(7) && bump_tri!(repos, (it.repo,), f.not_repos)
        others(8) && bump_tri!(labels, it.labels, f.not_labels)
    end
    (; shows, states, tags = tagn, kinds, lanes, repos, labels, authors)
end

"""Count a row towards each value it carries on one of the long axes, `vals`,
against what that axis keeps out, `not`.

The number beside a value is what `[+]` on it would bring, the rest of the
filter as it stands - its exclusions on the same axis included, since they
win. So a row carrying one excluded value counts towards that value alone,
which is what the `[-]` is holding out; one carrying two counts towards
neither, since taking one of them off would still leave the other; and one
carrying none counts towards everything it carries. On the repo axis a row
has one value and this is a plain tally."""
function bump_tri!(d::Dict{String,Int}, vals, not::Set{String})
    hit, h = 0, ""
    for v in vals
        isempty(v) && continue
        v in not && (hit += 1; h = v)
    end
    hit >= 2 && return
    for v in vals
        isempty(v) && continue
        (hit == 0 || v == h) && (d[v] = get(d, v, 0) + 1)
    end
end

apply_filters(f, all, m::Marks = Marks()) = [it for it in all if matches(f, it, m)]

"""Which axes list only what is applied, and reach the rest through the picker.

The pane used to try to show what was *available*, and there is too much of it:
~140 repos, several hundred labels, more authors than either. Showing the first
eight of them was a compromise that served neither purpose - too many rows to
skim and too few to choose from, in an order nobody could predict.

So these axes are a readout of what is *on*, and the picker row underneath is
where choosing happens. It has every value and it narrows by typing, which is
the only thing that scales to several hundred; and the pane collapses to the
length of the answer rather than the length of the question.

Category is exempt, and is the whole axis: a dozen or so values that are each
a different kind of work, short enough to read at a glance and the one nobody
would think to search for by name.
"""
const AXIS_APPLIED_ONLY = (:repo, :label, :author)

"""Which axes say no as well as yes: a value is `[+]` include, `[-]` exclude,
or `[ ]`, which asks nothing of it. `\u21b5` turns it through the three.

They are the long axes, the ones listed by what is applied. On an axis of a
few values leaving one out is checking the others; on a hundred repos or
several hundred labels "everything but this" had no other spelling, and it
is the commoner wish - the noisy repo, the `wontfix` label, the bot. An
exclusion wins over every inclusion, on its own axis and the others: what
you said you do not want is not brought back by something else you asked
for.

The short axes - `show`, `state`, `tag`, `kind`, `lane` - stay boxes, `[x]`
picked or not, where the boxes left unchecked already are the no. `[@]` is
a radio's, which no axis here is: the milestone picker under `;`.
"""
const AXIS_TRI = AXIS_APPLIED_ONLY

"What one of the `AXIS_TRI` axes keeps out, which is where `[-]` lands."
not_set(f::Filters, axis::Symbol) =
    axis === :repo ? f.not_repos : axis === :label ? f.not_labels : f.not_authors

"How a value of an `AXIS_TRI` axis is marked on the pane: `[+]`, `[-]` or `[ ]`."
tri_mark(f::Filters, axis::Symbol, v::AbstractString) =
    v in axis_set(f, axis) ? "[+] " : v in not_set(f, axis) ? "[-] " : "[ ] "

"""`[filters] pinned_repos` from the config: the repos listed on the pane
whether or not they are applied, as written there - a name or `owner/*`."""
pinned_filter_repos(cfg = config()) = jstrs(jdict(cfg, :filters), :pinned_repos)

"""`[events] repos` for the browser, or `keep` when the configuration does not
parse: a file mid-edit is not a reason to call every row foreign."""
function browser_polled(keep = nothing)
    try
        polled_sources(jdict(config(), :events))
    catch
        keep
    end
end

"Is this item followed foreign: see `foreign` in `refresh.jl`."
foreign(it::Item, polled) = polled !== nothing && foreign(it.url, it.lane, it.reply, polled...)

"""The repo axis in the order the pane lists it: the pinned repos first, in the
order they were written, then the rest alphabetically.

A pinned entry is listed whether it is applied or not, and at zero - the point
of pinning one is that it is in the same place every time, one `↵` away, and a
row that comes and goes with the count is not. `owner/*` is every repo of that
owner the corpus has, alphabetically, so the entry `[events] repos` already
takes is the entry this takes.
"""
function repo_axis(st)                  # a `BState`, which is defined after this file
    out = String[]
    for p in st.pinned::Vector{String}
        if endswith(p, "/*")
            for r in st.repos
                startswith(r, p[1:end-1]) && !(r in out) && push!(out, r)
            end
        else
            p in out || push!(out, p)
        end
    end
    npin = length(out)
    for r in st.repos
        r in out || push!(out, r)
    end
    (out, npin)
end

"The set an axis filters on, which is where a picked value lands."
axis_set(f::Filters, axis::Symbol) =
    axis === :lane ? f.lanes : axis === :repo ? f.repos :
    axis === :label ? f.labels : f.authors

"The same, for the four axes whose values are symbols rather than names."
sym_set(f::Filters, axis::Symbol) =
    axis === :show ? f.show : axis === :state ? f.state :
    axis === :kind ? f.kind : f.tags

"How a value of `axis` is written in the pane. Only the author axis has any."
axis_label(axis::Symbol, v::AbstractString) =
    axis !== :author ? String(v) :
    v == AUTHOR_ME ? string("me (", login(), ")") :
    v == AUTHOR_OTHERS ? "anyone else" : String(v)

"""The views `\'` offers, from the config, in the order they were written.

A view is a whole filter set under a name. The pane composes state × kind × repo
× label × author, which is enough to ask almost anything and far too much to
retype - so what was missing was never expressiveness, it was *recall*.

The defaults are deliberately composites. A single tag is already one `f`
away and needs no name; what needs one is the pair of axes nobody assembles
twice.

Read and never written: `data/config.toml` is the user's file, and `wl watching`
already established what this program does when it wants to suggest a line for
it - it prints one to paste.
"""
const VIEWS = [
    # The way back to where the browser opens, and the first row for the same
    # reason the import row leads the item list: a control nobody can find is a
    # control nobody uses. It names no axis at all, because the list it goes to
    # is what is left when every axis is off - and no `sort`, because each of
    # these three is what one of the orders was made for and `lane_sort` reads
    # it off the selection: this one by when it moved, the next by the later
    # of that and when you acted, the backlog by url.
    ("notification firehose — unread, open or closed", Dict{String,Any}()),
    # The two modes that are left. Which work is yours is the author axis; what
    # has moved is the base. One axis per question, and neither of them a lane.
    # This one is the *open* work, done or not: it names `show` and `state` the
    # way the backlog does, because left to the default it was the not-done
    # rows open or closed - your merged pull requests standing in for the ones
    # you have done and are still carrying, which is the opposite of what the
    # view is for.
    # Pull requests only (2026-10-01): an issue of yours is a report filed,
    # and the backlog has those; the work is what has a branch - a draft as
    # much as one that is ready, which is why both boxes are named. And an
    # adopted branch (2026-10-22), which has a branch and nothing else yet:
    # `kind_of` read it as an issue until it had a kind of its own.
    ("my work — my open pull requests and branches, done ones too",
                       Dict("author" => [AUTHOR_ME], "kind" => ["pr", "draft", "branch"],
                            "show" => ["not-done", "done"], "state" => ["open"])),
    # The backlog. It names `state` open only, which is the one place it and
    # the dashboard come apart: a closed thing that moved is news and belongs
    # in the firehose, and it is not work and does not belong here.
    ("open items — the backlog, done ones too",
                       Dict("show" => ["not-done", "done"], "state" => ["open"])),
    # The merge button's two lists, whoever's the pull request is: the one
    # waiting on a press and the one waiting on CI.
    ("ready to merge — approved and green",
                       Dict("tag" => ["ready"])),
    ("approved — CI not green yet",
                       Dict("tag" => ["approved"])),
    # The second look, by whose the silence is. Not done ones only, as the
    # default has it: `s` is how a row leaves, until it moves (`config.toml`,
    # `second_look_days`).
    ("second look, theirs — gone quiet on you",
                       Dict("tag" => ["second"], "kind" => ["pr", "draft"],
                            "author" => [AUTHOR_OTHERS])),
    ("second look, mine — gone quiet on them",
                       Dict("tag" => ["second"], "author" => [AUTHOR_ME])),
    # Until 2026-10-01 there were three more here - needs edits mine,
    # unanswered, snoozed - and none was used: each is a tag or two in `f`.
    # Which puts `everything` on `8` where it was `0`.
    # The corpus, which no longer has a keystroke of its own: it is the
    # dashboard with the two things it leaves out added back to it, and it
    # names all three because a view that names the axis names the whole of it.
    ("everything — done, filed and closed too",
                       Dict("show" => ["not-done", "done", "filed"])),
]

"The keys a view may name. Anything else in one is a misspelling; see `apply_view!`."
const VIEW_KEYS = ("show", "state", "tag", "kind", "lane", "repo", "label", "author",
                   "not_repo", "not_label", "not_author", "sort")

"The string axes a view names, each with the set it fills: `[+]` then `[-]`."
view_sets(f::Filters) =
    (("lane", f.lanes), ("repo", f.repos), ("label", f.labels), ("author", f.authors),
     ("not_repo", f.not_repos), ("not_label", f.not_labels),
     ("not_author", f.not_authors))

"Every view: the built-in ones, then whatever `[views]` in the config adds or replaces."
function views(cfg = config())
    out = Tuple{String,Any}[(n, d) for (n, d) in VIEWS]
    for (name, d) in get(cfg, "views", Dict{String,Any}())
        i = findfirst(x -> x[1] == String(name), out)
        i === nothing ? push!(out, (String(name), d)) : (out[i] = (String(name), d))
    end
    out
end

"""Apply one view, and answer with what it did.

A view sets every axis it names and clears every axis it does not, because half
of a remembered filter is worse than none: the point of a name is that pressing
it twice from different places lands in the same list.
"""
function apply_view!(st, d)
    f = Filters()
    bad = ""
    # Said rather than silently ignored. An axis takes a set, and an empty set
    # restricts nothing - so a value that is not one of the axis's would quietly
    # widen the view instead of narrowing it, which reads as a view that has
    # stopped filtering rather than as one that is misspelt. It cost a real bug
    # the day `mine` was removed: the built-in "red CI, mine" went on naming it
    # and went on returning the right twelve rows, because every `needs-edits`
    # item happened to be yours. `config.toml` writes these by hand.
    #
    # And no alias for a spelling that has been retired. `show` was `base`,
    # `read`, `filed`, `done` until 2026-09-21, when the boxes were renamed,
    # `done` moved from the closed-or-merged box to the read one, and open
    # against closed became `state`: a view from before, read quietly under
    # the new names, would show a different list than it says, so it is
    # reported here like a misspelt one.
    for (key, values, set) in (("show", SHOW, f.show), ("state", STATE, f.state),
                               ("tag", TAGS, f.tags), ("kind", KINDS, f.kind))
        haskey(d, key) || continue
        # Named means named *whole*, the not-done box included - a view that says
        # `show` says which of its boxes are checked, and one that says nothing
        # keeps the default the fresh `Filters` above already has. Emptying
        # first is what makes "the filed ones alone" nameable, and it is the
        # same rule as every other axis: a name means one list, from anywhere.
        empty!(set)
        v = d[key]
        for x in (v isa AbstractString ? [v] : v)
            k = Symbol(x)
            any(y -> y[1] === k, values) ? push!(set, k) :
                (bad = string(bad, " \u00b7 no ", key, " '", x, "'"))
        end
    end
    # And an axis that is not one of them is said too, for the same reason a
    # value that is not one of the axis's is: an unknown key filters nothing, so
    # a view that names one quietly shows more than it says. `seen` and
    # `sleep` were keys here until the dispositions merged, and a
    # `config.toml` still spelling them would otherwise go on working and mean
    # something else.
    for key in keys(d)
        key in VIEW_KEYS ||
            (bad = string(bad, " \u00b7 no axis '", key, "'"))
    end
    for (k, set) in view_sets(f)
        haskey(d, k) || continue
        v = d[k]
        for x in (v isa AbstractString ? [v] : v)
            push!(set, String(x))
        end
    end
    # A value both brought and kept out shows nothing of itself, which the
    # pane can mark only one way; said, like a misspelling, since a view
    # written so means something it does not look like.
    for (k, inc, exc) in (("repo", f.repos, f.not_repos), ("label", f.labels, f.not_labels),
                          ("author", f.authors, f.not_authors))
        for x in sort(collect(intersect(inc, exc)))
            bad = string(bad, " \u00b7 ", k, " '", x, "' is in not_", k, " too")
        end
    end
    st.filters = f
    # Cleared like every other axis when the view names none, and for the same
    # reason: a name has to mean the same list from wherever it is pressed, and
    # an order left over from the list you were in is not that. Naming one
    # overrides what the selection implies - `sort = "name"` on a selection
    # that would open by a clock. And an order that is not one of the four is
    # said, like a value on any other axis: `none` was the url order's name,
    # and a view still spelling it would otherwise sort by a symbol nothing
    # reads and cycle `w` from nowhere.
    order = haskey(d, "sort") ? Symbol(d["sort"]) : lane_sort(f)
    if !any(x -> x[1] === order, SORTS)
        bad = string(bad, " \u00b7 no sort '", d["sort"], "'")
        order = lane_sort(f)
    end
    st.sort = order
    refilter!(st; keeprow = false)
    string("[", filter_summary(f, st.sort), "]", bad)
end

"""The current filter written as the TOML line that would name it.

The browser does not write `data/config.toml`; this is the paste-able form, which is
the same answer `wl watching` gives for the repos you watch. A filter you got to
by hand is the one worth keeping, and it is also the one you cannot reconstruct
from memory an hour later.
"""
view_toml(f::Filters, order::Symbol, name::AbstractString = "a name") =
    join(vcat([string("[views.", repr(String(name)), "]")], view_lines(f, order)), "\n")

"The body of that: one `key = ...` line per axis that is applied."
function view_lines(f::Filters, order::Symbol)
    lines = String[]
    # Written unless it is what a view that names no `show` would get anyway -
    # which is the not-done box, not the empty set: `show = []` is a real
    # filter here, and one that has to survive being written down.
    for (key, values, set, quiet) in (("show", SHOW, f.show, SHOW_DEFAULT),
                                      ("state", STATE, f.state, STATE_DEFAULT),
                                      ("tag", TAGS, f.tags, Set{Symbol}()),
                                      ("kind", KINDS, f.kind, Set{Symbol}()))
        set == quiet && continue
        # In the axis's own order rather than the set's, so the same filter
        # writes the same line every time.
        push!(lines, string(key, " = [",
                            join([repr(String(k)) for (k, _) in values if k in set],
                                 ", "), "]"))
    end
    for (k, set) in view_sets(f)
        isempty(set) && continue
        push!(lines, string(k, " = [",
                            join([repr(x) for x in sort(collect(set))], ", "), "]"))
    end
    # Like `show`: written unless it is what a view naming no `sort` would
    # get anyway, which is the selection's own order and not any fixed one.
    order === lane_sort(f) || push!(lines, string("sort = ", repr(String(order))))
    lines
end

"""Rows for the filter pane: the way out, what to show and in which state, the
tags, the kinds and the lanes, all boxes, `[x]` or `[ ]`; then repo, label and
author, whose values are `[+]`, `[-]` or `[ ]` (`AXIS_TRI`).

Counts are computed against the other axes only, so a category shows how many
items selecting it would actually add rather than a total that ignores the rest
of the filter.
"""
function filter_rows(st)
    f, rows = st.filters, Tuple{Symbol,String,String}[]
    n = axis_counts(st)
    # The way out, at the top, for the same argument the import row won: `c`
    # has always done this and nothing on screen said so. It leads because a
    # filter you want to abandon is one you are already lost in, and the top of
    # the pane is the one place the cursor can reach without reading anything.
    push!(rows, (:reset, "", string("  ↺ clear every filter",
                                    isdefault(f) ? "" : "  (c)")))
    # The three axes that are about the item and you rather than about what it
    # is, then the one that is. `show`, `state` and `kind` partition the rows -
    # one value each - and the tags do not: a row can carry all three or none.
    # The number beside a box is
    # what checking it would bring, or what unchecking it would take away - the
    # same number either way, which is the only one worth printing next to a
    # control.
    #
    # Not done leads its axis and is a box like the other two, so the count
    # beside it says what the dashboard is currently worth and the cursor can
    # take it off. It is the one box whose being on is the default rather than a
    # choice, which is what `c` puts back.
    for (axis, label, values, tally, sel) in
            ((:show, "show", SHOW, n.shows, f.show),
             (:state, "state", STATE, n.states, f.state),
             (:tag, "tag", TAGS, n.tags, f.tags),
             (:kind, "kind", KINDS, n.kinds, f.kind))
        push!(rows, (:head, "", label))
        for (k, name) in values
            push!(rows, (axis, string(k), string(k in sel ? "[x] " : "[ ] ",
                                                 String(rowpad(name, 24)), get(tally, k, 0))))
        end
        push!(rows, (:head, "", ""))
    end
    repos, npinned = repo_axis(st)
    for (axis, label, values, tally) in ((:lane, "lane", st.lanes, n.lanes),
                                         (:repo, "repo", repos, n.repos),
                                         (:label, "label", st.labels, n.labels),
                                         (:author, "author", st.authors, n.authors))
        push!(rows, (:head, "", ""))
        push!(rows, (:head, "", label))
        sel = axis_set(f, axis)
        for (j, v) in enumerate(values)
            cnt = get(tally, v, 0)
            tri = axis in AXIS_TRI
            on = v in sel || (tri && v in not_set(f, axis))
            # `me` and `anyone else` are the axis's two controls rather than two
            # of its values, and a control is worth offering when it would
            # select nothing: that it selects nothing is the answer. Narrow to a
            # repo you have written nothing in and the whole axis used to
            # vanish - no rows at all, not even the half of it that had items.
            # A pinned repo is the same kind of thing: a row that is there to
            # be reached for, so it is there.
            always = (axis === :author && v in (AUTHOR_ME, AUTHOR_OTHERS)) ||
                     (axis === :repo && j <= npinned)
            # A label nothing here carries is noise - and there are hundreds of
            # them across this many repos. The zero-count skip is what keeps the
            # list to the ones worth seeing.
            cnt == 0 && !on && !always && continue
            # What is applied is listed, and on the long axes that is all that
            # is: the picker row below has every value and narrows by typing,
            # which is the only thing that scales to several hundred labels.
            # The pane is then as long as the answer rather than as long as the
            # question.
            (!on && !always && axis in AXIS_APPLIED_ONLY) && continue
            push!(rows, (axis, v, string(tri ? tri_mark(f, axis, v) : on ? "[x] " : "[ ] ",
                                         String(rowpad(axis_label(axis, v), 22)), "  ", cnt)))
        end
        # The rest of them, behind a picker you can type into. Offered even when
        # everything fits, so the row is in the same place every time.
        axis === :lane ||
            push!(rows, (:pick, string(axis),
                         string("  \u002b ", length(values), " ", label,
                                length(values) == 1 ? "" : "s", ", pick one\u2026")))
    end
    rows
end

"""What the filter row under the cursor means, in a sentence, for the foot of
the pane - or `""`.

The labels are a few words each, and the words are this program's: `lane`,
`tag`, `done` and `second look` were read by someone who had not read the
source and said nothing to them (2026-10-01). A sentence per row, rather than
longer labels, because the counts are aligned beside the labels and the help
is only wanted for the one row being decided about.
"""
function filter_help(axis::Symbol, val::AbstractString)
    axis === :reset && return "Back to the default: not done, open or closed, every tag, kind, lane, repo, label and author."
    axis === :pick && return string("Every ", val, " the dashboard has a row from, to type into and pick one.")
    v = Symbol(val)
    if axis === :show
        v === NOT_DONE && return "Somebody else did something on it since you last marked it done; what you did yourself never counts. The firehose."
        v === :done && return "Marked done (e, s), and nothing has moved since. It does not stay so by your leave: the moment somebody else acts on it, the row is not done again."
        v === :filed && return "Put away with x: out of the backlog for good, moved or not, though a move still shows it in the firehose. z, or x again, brings it back."
    elseif axis === :state
        v === :open && return "Open on GitHub."
        v === :closed && return "Closed or merged on GitHub, and every notice - a release or a CI run is news, not open work."
    elseif axis === :tag
        return get(TAG_HELP, v, "")
    elseif axis === :kind
        v === :pr && return "Pull requests that are not drafts."
        v === :draft && return "Draft pull requests: opened, and not yet asking to be merged."
        v === :branch && return "Adopted branches: a checkout's branch claimed as yours (a in the worktree list, wl adopt), with no pull request yet."
        v === :issue && return "Issues only."
        v === :notice && return "Notifications that are neither: a release, a CI run, a discussion."
    elseif axis === :lane
        return string("Came from: ", get(LANE_HELP, val,
                      "a search of yours, under [lanes] in data/config.toml."))
    elseif axis in AXIS_TRI
        what = axis === :repo ? "The repository the row is in." :
               axis === :label ? "A GitHub label the row carries." :
               val == AUTHOR_ME ? "Opened by you, or assigned to you." :
               val == AUTHOR_OTHERS ? "Opened by anybody but you." : "Opened by this login."
        return string(what, " \u21b5 turns it: [+] brings these, [-] keeps them out whatever else brings them, [ ] either.")
    end
    ""
end

"""What makes a row carry each tag: worked out every refresh, several to a row,
and any one checked brings the row. See `TAGS`."""
const TAG_HELP = Dict{Symbol,String}(
    :reply => "Tag: somebody named you within reply_days, and the last word is theirs.",
    :mentioned => "Tag: you were named on it at some point, by a notification or an @you in the thread.",
    :review => "Tag: your review was asked for, and you have not reviewed since their last push.",
    :edits => "Tag: changes requested, an unresolved thread, red CI, or the waiting-for-author label.",
    :ready => "Tag: approved, CI green, not a draft: waiting on somebody to press merge.",
    :approved => "Tag: approved and not a draft, but CI is pending, red or absent.",
    :second => "Tag: the author acted, and for second_look_days working days nobody has answered. s lays it down until it moves.",
    :touched => "Tag: you have acted on it from here: commented, reviewed, marked.",
    :drafts => "Tag: words you wrote on it here and have not sent; GitHub holds them as a pending review, and no search of it will list one; this does.",
    :snoozed => "Tag: snoozed with s, and the wake time is still to come.")

"Where a row on each lane came from: the search or the source that first claimed it. See `config.toml`."
const LANE_HELP = Dict{String,String}(
    "mine" => "the search for your open pull requests, under [lanes] in config.toml.",
    "review" => "the search for open pull requests your review was asked on.",
    "assigned" => "the search for open issues assigned to you.",
    "imported" => "I, by url, and fetched by url from then on.",
    "carried" => "a lane once and none now; kept, and asked by url.",
    "activity" => "the poll of a repository under [events] repos, seeing it move.",
    "notifications" => "a GitHub notification.",
    "backlog" => "the open list of a repository under [events] repos, when it was first polled.",
    "local" => "a branch adopted from a checkout, with no pull request.")

"""How many rows the foot of the filter pane takes, for a list `lh` rows tall:
a rule and three lines of `filter_help`, or nothing where that would leave too
little of the list. `mouse.jl` reads it too, so a click there toggles nothing."""
filter_help_h(lh::Int) = lh >= 20 ? 4 : 0

"""First selectable row of each group in the filter pane.

The groups are what you actually move between - the way out, then what else to
show, tag, kind, category, repo, label, author - and with a couple of hundred
labels one of them is long enough that stepping into it a row at a time is not
stepping into it.
"""
function filter_groups(rows)
    starts, prev_head = Int[], true
    for (j, r) in enumerate(rows)
        ishead = r[1] === :head
        (!ishead && prev_head) && push!(starts, j)
        prev_head = ishead
    end
    starts
end

"""Every value of one axis, as a picker you can type into.

`ChooseView` already narrows its options by `occursin` and hands back the one
picked, so this is a wiring job rather than a picker. The counts come from
`axis_counts`, which computes what each value would *add* against the rest of
the filter - the same number the listed rows show, and the one worth having
while choosing.

Values already applied, `[+]` or `[-]`, are left out, and so are the pinned
repos. They are on screen a few rows above, where `\u21b5` turns them. A pick
is a `[+]`; a second `\u21b5` on the row it becomes is the `[-]`.
"""
function pick_axis!(st, ctrl, axis::Symbol)
    n = axis_counts(st)
    tally = axis === :repo ? n.repos : axis === :label ? n.labels : n.authors
    values = axis === :repo ? (r = repo_axis(st); r[1][r[2]+1:end]) :
             axis === :label ? st.labels : st.authors
    sel, not = axis_set(st.filters, axis), not_set(st.filters, axis)
    opts = Tuple{String,Any}[(string(rpad(axis_label(axis, v), 30), " ",
                                     get(tally, v, 0)), v)
                             for v in values if !(v in sel) && !(v in not)]
    isempty(opts) && return false
    push_view!(ctrl, ChooseView(string("Filter by ", axis), "type to narrow", opts,
        v -> begin
            push!(axis_set(st.filters, axis), String(v))
            refilter!(st; keeprow = false)
            st.status = string("filtered: ", axis, " ", axis_label(axis, String(v)))
        end))
    true
end

"""Toggle whatever the filter cursor is on: a box flips, and a value on one of
the `AXIS_TRI` axes turns `[ ]` to `[+]` to `[-]` and back.

`ctrl` is only wanted by the row that opens a picker, and a caller that has none
gets everything else.
"""
function toggle_filter!(st, ctrl = nothing)
    rows = filter_rows(st)
    st.frow = clamp(st.frow, 1, length(rows))
    (axis, val, _) = rows[st.frow]
    if axis in (:show, :state, :tag, :kind)
        set, v = sym_set(st.filters, axis), Symbol(val)
        v in set ? delete!(set, v) : push!(set, v)
        # A selection brings its order with it. `w` is still the override, and
        # it lasts until the selection changes again - which is the only rule
        # here that can be stated in one sentence, and the reason it is this one.
        st.sort = lane_sort(st.filters)
    elseif axis === :reset
        # The same jump `c` makes: `\`` goes back to whatever was applied
        # before, which is what makes clearing safe to try.
        isdefault(st.filters) && return false
        st.filters = Filters()
    elseif axis === :pick
        ctrl === nothing && return false
        return pick_axis!(st, ctrl, Symbol(val))
    elseif axis in AXIS_TRI
        inc, exc = axis_set(st.filters, axis), not_set(st.filters, axis)
        if val in inc
            delete!(inc, val); push!(exc, val)
        elseif val in exc
            delete!(exc, val)
        else
            push!(inc, val)
        end
    elseif axis === :lane
        set = axis_set(st.filters, axis)
        val in set ? delete!(set, val) : push!(set, val)
    else
        return false
    end
    refilter!(st; keeprow = false)
    true
end

"Does this item answer to `/query`? Title or ref, case-insensitively."
hits(it::Item, q::AbstractString) =
    occursin(lowercase(q), lowercase(it.title)) || occursin(lowercase(q), lowercase(it.ref))

"""The list in the order it was already being read in.

`fresh` is the list as the sort would have it now; `prev` is the list on
screen. A row in both keeps its place among the rows that stayed, one that
arrives goes where the sort puts it among them, and one that left is gone -
so the order the reader opened is the order they read, until they ask for
another.

The sort key moves under a list that is being read: the bundle re-read under
the cursor (`collect_meta!`) brings a fresh `moved_at` for the one row, and a
re-sort put that row - the one being read - somewhere else on the screen. A
note, a snooze put on and undone, a label: each is one row changed and the
whole list re-ordered around it, on an order the reader had already taken in.
"""
function held_order(fresh::Vector{Item}, prev::Vector{Item})
    (isempty(prev) || isempty(fresh)) && return fresh
    pos = Dict{String,Int}(it.url => i for (i, it) in enumerate(prev))
    kept = sort!([it for it in fresh if haskey(pos, it.url)]; by = it -> pos[it.url])
    k, out = 1, Item[]
    for it in fresh
        push!(out, haskey(pos, it.url) ? kept[k] : it)
        haskey(pos, it.url) && (k += 1)
    end
    out
end

"""Rebuild `st.items` from the filters, and decide where the cursor lands.

`keeprow` is the difference between the list changing under the reader and the
reader asking for a different list. Marking something read in the unread lane,
archiving, snoozing and undoing all take one row out of the list being read, and
there the cursor belongs on whatever moved up into its place. Choosing a view, a
filter or a search asks for a list that has nothing to do with where the cursor
was in the last one, and those pass `keeprow = false` and open at the top.

The order is the same distinction, read off what the list is *of*: the
filters, the sort and the list search, written the way a view is
(`view_lines`) and kept as `orderkey`. While those stand, a refilter keeps the
order the reader has (`held_order`); the moment any of them changes - a view,
a filter, `w`, a search - the list is another list and is sorted afresh. So
is one that asks (`resort`), which is a refresh landing: the same list, with
what moved in it moved to where the order says.

`guest` is a jump's: the url of a row the filters hide, to be shown in this
list anyway (`st.guest`), until another list is asked for.

`hold` is facts arriving, where every other refilter is a key: the bundle
re-read under the cursor, a refresh landing, another window's write. A row
those take out of the list is taken out from under whoever is reading it, so
the one under the cursor stays, as the guest. julia#37822 was a light row,
unread on GitHub's `updated` - a label - and the bundle fetched for looking at
it said nothing had moved it: read, gone from the firehose, and the cursor on
the row below while the pane was still being read. A mark is the other case
and is not held: `e` takes the row out because it was asked to.
"""
function refilter!(st; keeprow::Bool = true, resort::Bool = false,
                   guest::Union{Nothing,String} = nothing, hold::Bool = false)
    keep = (st.sel == 0 || isempty(st.items)) ? "" : st.items[st.sel].url
    # Re-read here rather than per frame: this runs when something has changed,
    # and `render` is pure. The `touched` lane is membership in this map, so it
    # has to be current for a row to arrive in it. One read of `local.toml` for
    # both of the maps that come out of it, which is what one file buys.
    m = load_marks()
    st.touched = field_marks(m, "touched")
    st.drafts = field_marks(m, "draft")
    st.done = field_marks(m, "done")
    st.sources = source_since()
    st.archived = archived_map()
    st.wakes = wake_map()
    st.snoozes = field_marks(m, "last_snooze")
    # And the one record that is not in the file: whose agent rang. A
    # process, the same as the reads above are a file.
    st.rang = rang_urls()
    # A notice whose block has gone - dismissed here, or by `wl done` in
    # another shell - is gone from the list: its block is its seen bit, and
    # there is nothing left for it to be.
    if any(isnotice, st.all)
        standing = notice_keys()
        filter!(it -> !isnotice(it) || it.url in standing, st.all)
    end
    key = string(join(view_lines(st.filters, st.sort), "\n"), "\n/",
                 st.searchin === :list ? st.search : "")
    # The guest is a row a jump went to that the filters hide: shown where the
    # sort puts it among the rows they do not, rather than the filters cleared
    # to reach it, which threw away the list being read to show one row of
    # another. It stays while this list does - a key that marks it leaves it
    # where it is, as the cursor being on it would - and goes the moment
    # another list is asked for, or when the filters come to show it anyway.
    (!keeprow || key != st.orderkey) && (st.guest = "")
    guest === nothing || (st.guest = guest)
    listed = apply_filters(st.filters, st.all, Marks(st))
    hold && !isempty(keep) && !any(it -> it.url == keep, listed) && (st.guest = keep)
    g = isempty(st.guest) ? nothing : findfirst(it -> it.url == st.guest, st.all)
    if g === nothing || any(it -> it.url == st.guest, listed)
        st.guest = ""
    else
        push!(listed, st.all[g])
    end
    fresh = sortitems(listed, st.sort, st.touched)
    st.items = (resort || !keeprow || key != st.orderkey) ? fresh : held_order(fresh, st.items)
    st.orderkey = key
    # The text filter sits on top of the tag axes rather than inside `Filters`,
    # so the counts in the filter pane keep describing the tags alone - which is
    # what they are for.
    # Only a search started in the list narrows it. One begun in the thread is
    # about the thread, and should not quietly filter the list out from under
    # the cursor the next time anything rebuilds it.
    # The guest is not narrowed by it either: it is there because it was asked
    # for by name.
    (isempty(st.search) || st.searchin !== :list) ||
        (st.items = [it for it in st.items if it.url == st.guest || hits(it, st.search)])
    i = findfirst(x -> x.url == keep, st.items)
    # Stay on the same item when possible, and failing that on the same *row* -
    # whatever moved up into the place being read. `e` in the unread lane is the
    # case: the row it marks done leaves the lane it is in, and a cursor thrown
    # to the top of the list by that turns reading an inbox into `e`, scroll
    # back down, `e`, scroll back down.
    #
    # The import row only when there is no item at all to be on. Deliberately
    # not sticky: you land on that row by moving to it, and a rebuilt list that
    # has work in it should open on the work rather than on the way to add more.
    #
    # `top` is left where it is for the same reason the row is: `window`
    # re-aims it around the cursor, so an unchanged one leaves the row being
    # read where it is on the screen rather than scrolling the list under it.
    st.sel = isempty(st.items) ? 0 :
             something(i, keeprow ? clamp(st.sel, 1, length(st.items)) : 1)
    keeprow || (st.top = 1)
end

"""What to say of a `hold` that kept the row under the cursor, or `""` where it
kept none; `was` is the guest from before it."""
held_said(st, was::AbstractString) =
    (isempty(st.guest) || st.guest == was || st.sel == 0) ? "" :
    string(st.items[st.sel].ref, " left this list \u00b7 shown though the filter hides it")

"One-line summary of what is applied, for the frame title."
function filter_summary(f, order::Symbol = lane_sort(f))
    parts = String[]
    # Not done is not named while it is on, on the argument the sort key makes
    # a few lines down: it is true of almost every screen there is, so saying it
    # on each one is a phrase the reader stops seeing. What is worth saying is
    # what has been added to it - and where nothing else is applied either, the
    # dashboard is the whole answer and is said at the end. Both states are on
    # by default and as unremarkable while they are; what is said about them is
    # an *absence*, since a dashboard without its closed rows is a narrower
    # list than the one the browser opens on, and "open only" is what it is.
    #
    # Off, not done is the most important thing on the screen and is said
    # first: a list with the dashboard taken out of it looks like a list that
    # has lost rows, and "only" is the word that stops it reading as a bug.
    if NOT_DONE in f.show
        rest = [last(x) for x in SHOW if first(x) !== NOT_DONE && first(x) in f.show]
        isempty(rest) || push!(parts, string("also ", join(rest, "+")))
    else
        rest = [last(x) for x in SHOW if first(x) in f.show]
        push!(parts, isempty(rest) ? "nothing shown" : string("only ", join(rest, "+")))
    end
    if f.state != STATE_DEFAULT
        push!(parts, isempty(f.state) ? "nothing shown" :
                     :open in f.state ? "open only" : "closed only")
    end
    isempty(f.tags) ||
        push!(parts, join([last(x) for x in TAGS if first(x) in f.tags], "+"))
    isempty(f.kind) ||
        push!(parts, join([last(x) for x in KINDS if first(x) in f.kind], "+"))
    # Named only when it is not the order this selection opens in. Newest-first
    # is the default everywhere now, and a summary that says so on every screen
    # is a phrase the reader stops seeing and a footer three words narrower for
    # the keys - while an order somebody chose with `w` is exactly what wants
    # saying, and stops being said the moment the selection changes it back.
    #
    # Not `sort`: that is the name of the function two lines down, and shadowing
    # it turned `sort(collect(f.lanes))` into a call on a Symbol.
    order === lane_sort(f) ||
        push!(parts, order === :moved ? "by when it moved" :
                     order === :latest ? "by when anything happened" :
                     order === :touched ? "by when you acted" : "by url")
    # What is kept out is said beside what is brought, with a `not`: the two
    # read as one clause each, and a list missing rows it was not asked to
    # miss is the thing the title is there to explain.
    authors(s) = join(sort([axis_label(:author, a) for a in s]), "+")
    repos(s) = join([last(split(r, '/')) for r in sort(collect(s))], "+")
    isempty(f.authors) || push!(parts, authors(f.authors))
    isempty(f.not_authors) || push!(parts, string("not ", authors(f.not_authors)))
    isempty(f.lanes) || push!(parts, join(sort(collect(f.lanes)), "+"))
    isempty(f.repos) || push!(parts, repos(f.repos))
    isempty(f.not_repos) || push!(parts, string("not ", repos(f.not_repos)))
    isempty(f.labels) || push!(parts, join(sort(collect(f.labels)), "+"))
    isempty(f.not_labels) || push!(parts, string("not ", join(sort(collect(f.not_labels)), "+")))
    isempty(parts) && push!(parts, "unread")
    join(parts, " · ")
end

"""Where the browser was when it last closed - `data/view.toml`.

The filter, its order, the item under the cursor and which of its views was
up: enough to reopen in the same place, which is what a stray `q` used to
cost and what a terminal that went away always did. Written whole on the way
out, since it is one record and not a file anybody edits; read once at
launch. An item the list does not show - read since, filed, or reached by a
jump past the filters in the first place - comes back as the guest
(`refilter!`), as `` ` `` brings one back: the row is what was being looked
at, and a list opening at its top instead was the place lost for exactly the
item gone to by name. One the corpus no longer carries leaves the cursor at
the top.

Not `local.toml`: that is judgement, written key by key and never rewritten.
This is where you were, and it is nothing without the corpus beside it.
"""
const VIEWFILE = Ref("")
viewfile() = isempty(VIEWFILE[]) ? datapath("view.toml") : VIEWFILE[]

const VIEW_MODES = (:comments, :diff, :pushed, :checks)

function save_view(st)
    lines = vcat(["# Where the browser was when it last closed, read back at the next",
                  "# launch. Written whole on the way out; `` ` `` is the way back to the",
                  "# firehose from a view it restored.",
                  "[view]"], view_lines(st.filters, st.sort), [""])
    u = curl(st)
    if !isempty(u)
        push!(lines, "[at]", string("item = ", repr(u)),
              string("mode = ", repr(String(st.mode))), "")
    end
    try
        write_atomic(viewfile(), join(lines, "\n"))
    catch
        # Nothing on screen to say it to, and nothing lost but where you were.
    end
end

"""Reopen where the last run closed, and say so on the status row. Answers
whether anything was restored."""
function restore_view!(st)
    f = viewfile()
    isfile(f) || return false
    d = try
        TOML.parsefile(f)
    catch
        return false
    end
    v = get(d, "view", nothing)
    v isa AbstractDict || return false
    # The list it opens on without a file is the first spot back from the
    # one restored: `\`` is the way to the firehose from wherever you were.
    note_place!(st)
    said = apply_view!(st, v)
    at = jobj(d, :at)
    item = jstr(at, :item, "")
    hidden = !isempty(item) && !any(x -> x.url == item, st.items)
    hidden && refilter!(st; guest = item)
    i = findfirst(x -> x.url == item, st.items)
    i === nothing || (st.sel = i)
    m = Symbol(jstr(at, :mode, "comments"))
    m in VIEW_MODES && (st.mode = m)
    st.status = string("where you were: ", said, hidden && i !== nothing ?
                       " \u00b7 shown though the filter hides it" : "")
    true
end
