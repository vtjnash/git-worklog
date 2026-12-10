
# --- the metadata pane ------------------------------------------------------

"""One person's review, as the colour and the glyph it is drawn in.

A function and not the `Dict` this was, because a `Dict` is built when the
module loads and `__init__` reads the theme after that - so it would have
captured five empty strings, once, for good. Every colour in the program is a
field read at the moment of drawing for the same reason.
"""
rev_mark(state::AbstractString) =
    state == "APPROVED" ? (THEME.settled, "✓") :
    state == "CHANGES_REQUESTED" ? (THEME.blocked, "✗") :
    state == "COMMENTED" ? (THEME.dim, "·") :
    state == "DISMISSED" ? (THEME.dim, "✗") :
    state == "PENDING" ? (THEME.waiting, "…") : (THEME.dim, "?")

"""
    load_meta!(st)

Fetch what the metadata pane needs for the selected item, off the key loop.

Separate from `load_nodes!` because it does not change with the mode: switching
between the thread, the diff and the checks re-reads the body three times, but
the reviewers and the labels are the same each time.

`fresh` is `R`: past every cache, and past the dwell too - a key pressed on the
item is not the cursor passing over it.
"""
function load_meta!(st::BState; fresh::Bool = false)
    (isempty(st.items) || st.sel == 0) && return
    note_sel!(st)
    it = st.items[st.sel]
    st.metakey == it.url && return
    # Cleared before the dwell rather than after it: what is here is the last
    # item's, and it must not stand under this one's title for a quarter of a
    # second. The pane says "loading…" meanwhile - `meta_waiting` reads the
    # dwell as waiting, which it is.
    st.metakey = ""
    st.meta = nothing
    st.checks = nothing
    st.merge = nothing
    st.metapending = nothing
    st.mergepending = nothing
    st.metastale = false
    st.metaat = 0.0
    st.bundletried = ""      # once per selection, and this is a new one
    !fresh && held!(st, meta_cached(it)) && return
    st.metakey = it.url
    start_meta!(st, it, fresh ? :fresh : :load)
end

"Does the pane want `mergeable` for `it`? Only while there is a merge to be had."
merge_wanted(it::Item) = it.is_pr && (isempty(it.state) || it.state == "OPEN")

"""Is everything the pane shows for `it` on disk - anything to put up without a
request? Asked before a load is held for the dwell: a cached item is never held."""
meta_cached(it::Item) =
    cache_has(Events.meta_key(it.url)) &&
    (!it.is_pr || cache_has(checks_key(it.repo, it.number))) &&
    (!merge_wanted(it) ||
     Events.merge_usable(cache_get(Events.merge_key(it.url), MERGE_FRESH[];
                                   keep_s = CACHE_KEEP[]), MERGE_FRESH[]))

"""Start the two metadata tasks for `it`, under one of three windows.

`:load` is the cursor landing: an entry within `CACHE_KEEP` goes up at once,
and `collect_meta!` marks it stale past `CACHE_FRESH` so that a re-read runs
behind it. `mergeable` has its own window, `MERGE_FRESH` - a clean answer past
it is not shown, and a conflict is shown like anything else; see `merge_state`.

`:quiet` is that re-read: plain fresh-or-miss at the same windows, so that only
what is actually old is asked for again. The metadata and the checks share a
window; the merge keeps its own unless the conflict on screen is the thing
that is old, in which case it is asked at the shorter one. This is the one
place a conflict is ever re-asked before `MERGE_FRESH`.

`:fresh` is `R`: past everything.

**The bundle rides on the re-read.** The row itself - the tags, the CI, the
head, everything `derive!` makes - is as old as the refresh that last asked
about it, and for a row outside the open work that is the last time a clock
said it moved. So a `:quiet` or `:fresh` read that finds the bundle older than
`CACHE_FRESH` (or missing: a light row the poll or a thread made) asks for it
too - `fetch_bundle`, one GraphQL request, a second - and `collect_meta!` puts
the answer in the list. Never on `:load`: the row is already on screen, and a
request per keystroke while `j` is held is what the dwell exists to prevent.
Once per selection, `bundletried`, so a fetch that fails does not fail again
every second.
"""
function start_meta!(st::BState, it::Item, how::Symbol)
    ttl, keep = how === :fresh ? (0.0, 0.0) :
                how === :quiet ? (CACHE_FRESH[], CACHE_FRESH[]) :
                                 (CACHE_FRESH[], CACHE_KEEP[])
    mttl = how === :fresh ? 0.0 :
           how === :quiet && (mg = st.merge) !== nothing && mg.mergeable == "CONFLICTING" ?
               CACHE_FRESH[] : MERGE_FRESH[]
    mkeep = how === :load ? CACHE_KEEP[] : mttl
    tag = how === :load ? "" : how === :quiet ? " quiet" : " fresh"
    # `R` reads past the checks' own window, so it cannot join the ordinary
    # read of the same item - that is the read it was pressed to go past.
    st.metapending = fetching(string("meta ", it.url, tag)) do
        try
            # An adopted branch has nothing on GitHub to ask about, and its
            # `local:` url is not one the request could be made of anyway;
            # nor has a notice, whose facts are all on its row, and which has
            # no checkout for a session to be in.
            rows = session_list()
            (meta = ghitem(it) ?
                        Events.itemmeta(it.url, it.is_pr; ttl = ttl, keep = keep) : nothing,
             checks = it.is_pr ?
                 check_contexts(it.repo, it.number; ttl = ttl, keep = keep) : nothing,
             sessions = rows,
             copy = isnotice(it) ? "" : item_place(it; items = st.all))
        catch e
            (meta = nothing, checks = nothing, sessions = Session[], copy = "",
             err = first(sprint(showerror, e), 120))
        finally
            wake!(st.wake)
        end
    end
    # Whether it can be merged is asked here and nowhere else: the lanes do
    # not fetch `mergeable`, since asking is what makes GitHub compute it and
    # a page that asked took four times as long. One pull request, on the one
    # occasion the answer is wanted, and only while it is open - a merged one
    # has no merge left to be possible.
    #
    # **A task of its own**, beside the one above rather than inside it. The
    # answer comes back well after the reviews and the checks do - it is the
    # computation the lanes were made to stop waiting for - and the thread,
    # the reviewers and the check tally are all on screen before it lands.
    st.mergepending = merge_wanted(it) ?
        fetching(string("merge ", it.url, tag)) do
            try
                Events.merge_state(it.url; ttl = mttl, keep = mkeep)
            catch
                nothing
            finally
                wake!(st.wake)
            end
        end : nothing
    if how === :fresh || (how === :quiet && st.bundletried != it.url &&
                          bundle_age(it) > CACHE_FRESH[])
        st.bundletried = it.url
        st.bundlepending = fetching(string("bundle ", it.url, tag)) do
            try
                fetch_bundle(it)
            catch
                nothing
            finally
                wake!(st.wake)
            end
        end
    end
    st
end

"""Re-read the metadata on screen, under it.

What makes it a refresh is what it does not do: `st.meta`, `st.checks` and
`st.merge` stay where they are until the answer lands, and a failed answer
leaves them there. Only for the item the cursor is on, and only when nothing
about it is already in the air.
"""
function refresh_meta!(st::BState)
    (isempty(st.items) || st.sel == 0) && return false
    it = st.items[clamp(st.sel, 1, length(st.items))]
    st.metakey == it.url || return false
    (st.metapending === nothing && st.mergepending === nothing &&
     st.bundlepending === nothing) || return false
    start_meta!(st, it, :quiet)
    true
end

"""Is the pane waiting on `it` - a fetch in the air, or a load the dwell is
holding? Either way the honest word is "loading…" rather than "—"."""
meta_waiting(st::BState, it::Item) =
    st.metakey == it.url ? st.metapending !== nothing : st.selurl == it.url
merge_waiting(st::BState, it::Item) =
    st.metakey == it.url ? st.mergepending !== nothing : st.selurl == it.url

function collect_meta!(st::BState)
    # Each of the three lands on its own; the merge answer is the late one, and
    # a frame that has the reviews should not wait for it.
    got = false
    bt = st.bundlepending           # locals, so the tests narrow them
    if bt !== nothing && istaskdone(bt)
        b = try
            fetch(bt)
        catch
            nothing
        end
        st.bundlepending = nothing
        # The row on screen, replaced by the exact one - tags, CI, head, the
        # mark. `replace_item!` refilters, and keeps the cursor on the url -
        # held as the guest where the exact row is one the filters hide.
        if b !== nothing
            was = st.guest
            replace_item!(st, b; hold = true)
            said = held_said(st, was)
            isempty(said) || (st.status = said)
        end
        got = true
    end
    gt = st.mergepending
    if gt !== nothing && istaskdone(gt)
        m = try
            fetch(gt)
        catch
            nothing
        end
        # A re-read that failed leaves the answer it was re-reading; a load
        # that failed had nothing there to leave.
        m === nothing || (st.merge = m)
        st.mergepending = nothing
        # A conflict is shown for as long as anything else, and re-asked at
        # the same window as the rest - the one answer that is not re-asked
        # here is a clean one, which `merge_state` drops on its own past
        # `MERGE_FRESH`. Never off a failure: the entry that failed to re-read
        # is still old, and would arm this again every second.
        m !== nothing && m.mergeable == "CONFLICTING" &&
            cache_age(Events.merge_key(st.metakey)) > CACHE_FRESH[] &&
            (st.metastale = true)
        got = true
    end
    mt = st.metapending
    if mt === nothing
        got && arm_refresh!(st)
        return got
    end
    istaskdone(mt) || return got
    r = try
        fetch(mt)
    catch
        (meta = nothing, checks = nothing, err = "load failed")
    end
    if hasproperty(r, :err) && st.meta !== nothing
        # A re-read nobody asked for must not take the pane away from someone
        # reading it. What is there stays, and is not marked stale again: the
        # entry that failed to re-read is still old, and would only fail again.
    else
        st.meta = r.meta
        st.checks = r.checks
        i = findfirst(x -> x.url == st.metakey, st.all)
        it = i === nothing ? nothing : st.all[i]
        # As of the older of the two entries it was read from: a cached copy is
        # as old as the entry, and the stamp says what is on screen.
        st.metaat = hasproperty(r, :err) ? 0.0 :
            it === nothing || !ghitem(it) ? time() :
            time() - min(max(cache_age(Events.meta_key(it.url)),
                             it.is_pr ? cache_age(checks_key(it.repo, it.number)) : 0.0),
                         time())
        # Old enough to want re-reading behind what just went up. Not off a
        # failure, for the reason above; and either half is enough, since the
        # re-read asks only for what is actually old.
        !hasproperty(r, :err) && it !== nothing && ghitem(it) &&
            (cache_age(Events.meta_key(it.url)) > CACHE_FRESH[] ||
             (it.is_pr && cache_age(checks_key(it.repo, it.number)) > CACHE_FRESH[]) ||
             (st.bundletried != it.url && bundle_age(it) > CACHE_FRESH[])) &&
            (st.metastale = true)
    end
    hasproperty(r, :sessions) && (st.sessions = r.sessions)
    hasproperty(r, :copy) && (st.itemcopy = r.copy)
    # A draft left on this pull request by an earlier session, which nothing
    # here would otherwise know about. This is also the only thing that ever
    # contradicts the `drafts` lane: the mark is written by this program as it
    # writes comments, and a review submitted from github.com would leave one
    # standing forever - so what the metadata says about the item on screen is
    # taken as the answer, in both directions.
    sm = st.meta                    # a local, so the test narrows it
    if sm !== nothing && !isempty(st.metakey)
        if !isempty(sm.pending)
            haskey(st.drafts, st.metakey) ||
                (draft!(st.metakey); st.drafts = load_drafts())
            # Adopted only when the batch in hand is nothing or is this item's
            # own: a draft being carried on another item must not be dropped for
            # one read off this one. The count is what GitHub last said of this
            # draft (`known_review`: asked by `itemmeta`, rewritten by every
            # mutation), which is newer than anything this session tallied;
            # this session's where nothing was ever asked, and none at all
            # where it has none either.
            inhand = st.batch
            if inhand === nothing || inhand.url == st.metakey
                i = findfirst(x -> x.url == st.metakey, st.all)
                k = Events.known_review(st.metakey)
                n = k !== nothing && k.review == sm.pending ? k.n :
                    inhand === nothing ? 0 : inhand.n
                i === nothing || (st.batch = mkbatch(st.metakey, st.all[i].ref, sm.pending, n))
            end
        elseif haskey(st.drafts, st.metakey)
            # Gone: sent or discarded somewhere else. The row is left where it
            # is until the list is next rebuilt - this arrives while you are
            # reading, and nothing you are reading should move underneath you.
            undraft!(st.metakey); st.drafts = load_drafts()
            inhand = st.batch
            inhand === nothing || inhand.url != st.metakey || (st.batch = nothing)
        end
    end
    st.metapending = nothing
    arm_refresh!(st)
    true
end

"""A GitHub timestamp as `2026-09-08 01:36`, in the zone you are in (`set_tz!`),
or `""` for anything unparseable.

Its own function because "" has to survive it: a synthetic row - an unread
thread the poll found, an adopted branch - carries no timestamps at all, and the
metadata pane skips an empty value rather than printing an empty row.
"""
when_str(s::AbstractString) = (t = ts(s); t === nothing ? "" : local_str(t))

"""The same, with how long ago that was beside it, dim: `2026-09-08 01:36
3d ago`. The reader was doing the subtraction on every date the pane shows.
Off `at`, the frame's clock, and worked out per frame - never kept on the
item, which is the same rule as `age`."""
when_str(s::AbstractString, at::DateTime) = (w = when_str(s); isempty(w) ? row("") :
    w * "  " * faced(ago_str(s, at), THEME.dim))

"""What has moved since you read the item, newest first, in the pane's
words - `pushed`, `comment`, `reviewed`, `review requested`, `assigned`,
`merged`/`closed`/`reopened`, `CI failed`, `new`, `woke`, `updated` - or
nothing for an adopted branch, which no clock moves.

Read off the item against the done stamp - the same stamp `seen_of` compares,
so the words are the unread - and not off a record: the wake table's keys are
each the time somebody else last did the thing, and every one past the stamp
is a thing that happened since you looked. Computed here, per frame, so `e`
empties it and a stamp that moves back fills it, with no refresh between.

Two movements have no time of their own to compare, and for those the
refresh's own answer stands in: the key it kept beside the stamp
(`moved_by`) is the *last* movement, dated `moved_at`, and is listed
whatever it was - the bool that rose (`CI failed`), the force-push of an
older commit whose date cannot account for it. `new` says the row itself
arrived, and is said only when nothing since is. A push is dated by the head
only while the head is theirs: after a push of your own the date is yours,
and their push before it is the refresh's to remember.

Beside the table: a snooze that ran out (`woke`), a light row (`updated`),
which has the poll's clock and nothing else, and an agent that rang on the
item (`agent`) - first, since it is standing now whatever else moved when,
and on a local row too, which is the one kind of movement one can have.
"""
function moved_words(it::Item, m::Marks)
    words = table_words(it, m)
    it.url in m.rang ? pushfirst!(words, "agent") : words
end

"The words off the wake table alone; `moved_words` puts the agent's in front."
function table_words(it::Item, m::Marks)
    ghitem(it) || return String[]
    stamp = get(m.done, it.url, nothing)
    stamp === nothing && (stamp = floor_of(it, m.sources))
    # Never in front of you at all: everything on it is new, and one word
    # says so.
    # Opened by you, with nothing since: `seen_of`'s exception, said the same
    # way - its arrival is not a movement, and there is no word for it.
    opened = it.moved_by == "opened"
    stamp === nothing && !opened && return ["new"]
    stamp = something(stamp, "")
    evs = Tuple{String,String}[]          # (when, word), to sort newest first
    keys = get(TRACK_KEYS, it.track, TRACK_KEYS["normal"])
    for k in keys
        t = key_at(it, k)
        isempty(t) || t <= stamp || push!(evs, (t, moved_word(k, it)))
    end
    moved = opened ? "" : something(moved_of(it), "")
    wake = get(m.wake, it.url, nothing)
    wake !== nothing && wake <= m.now && wake > stamp && push!(evs, (wake, "woke"))
    # The last movement as the refresh recorded it, which is the one the
    # timed keys cannot always say: dated by the stamp it set.
    if moved > stamp && !isempty(it.moved_by) && (it.moved_by != "new" || isempty(evs))
        push!(evs, (moved, moved_word(it.moved_by, it)))
    end
    isempty(evs) && return moved > stamp ? [isempty(it.moved_at) ? "updated" : "moved"] : String[]
    sort!(evs; by = first, rev = true)
    unique!(last.(evs))
end

"""The time on the item of one key of the wake table, or `""`: a push only
while the head is theirs, and a bool, which has no time, never."""
key_at(it::Item, k::AbstractString) =
    k == "their_head" ? (it.head_by == login() ? "" : it.head_at) :
    k == "their_comment_at" ? it.their_comment_at :
    k == "review_at" ? it.review_at :
    k == "review_requested_at" ? it.review_requested_at :
    k == "ready_at" ? it.ready_at :
    k == "assigned_at" ? it.assigned_at :
    k == "state_at" ? it.state_at : ""

"""What the last movement was, in the pane's words, for the `moved` row: the
key the refresh kept beside the stamp (`moved_by`), else - where that says
only that the row arrived, `new`, or says nothing - the key of the table
whose time is the stamp. `""` when neither can say."""
function last_moved_word(it::Item)
    by = it.moved_by
    isempty(by) || by in ("new", "opened") || return moved_word(by, it)
    for k in get(TRACK_KEYS, it.track, TRACK_KEYS["normal"])
        t = key_at(it, k)
        !isempty(t) && t == it.moved_at && return moved_word(k, it)
    end
    ""
end

"The CI state as the mergeable row repeats it, or nothing for no CI."
ci_word(ci::AbstractString) =
    ci == "SUCCESS" ? "CI passed" :
    ci in ("PENDING", "EXPECTED") ? "CI pending" :
    ci in ("FAILURE", "ERROR") ? "CI failed" : ""

"""The pane's word for a key of the wake table; the state's own for a close.
`human_comment_at` was `loose`'s comment key until 2026-11-12, and a row it
last moved still says so in `moved_by` until something moves it again."""
moved_word(k::AbstractString, it::Item) =
    k == "their_head" ? "pushed" :
    k in ("their_comment_at", "human_comment_at") ? "comment" :
    k == "review_at" ? "reviewed" :
    k == "review_requested_at" ? "review requested" :
    k == "ready_at" ? "ready for review" :
    k == "assigned_at" ? "assigned" :
    k == "state_at" ? (it.state == "OPEN" ? "reopened" : lowercase(it.state)) :
    k == "ci_failed" ? "CI failed" :
    k == "new" ? "new" : "moved"

"""Lines for the metadata pane: what is true of this item, rather than what is
in it.

Everything cheap comes from the fetched row and is on screen immediately; the two
that need a request - who has actually reviewed, and the per-check breakdown -
arrive when `load_meta!` lands and say so until then.
"""
function meta_lines(st::BState, it::Union{Nothing,Item}, w::Int,
                    at::DateTime = utcnow())
    it === nothing && return Styled[]
    out = Styled[]
    # One reading of the marks and one clock for the whole pane: every date on
    # it is placed against `at`, and the snooze is asleep or woken by it.
    marks = Marks(st, at)
    head(t) = push!(out, faced(t, THEME.bold))
    # A value longer than the pane wraps under itself, at the value column:
    # "asked, then quiet for 12 work days" and "blocked — a required review or
    # check is missing" were being cut at the pane's edge, and a fact cut is a
    # fact half-said. The pane grows by the row; `meta_hold!` is what the
    # layout reads, so the split follows.
    kv(k, v::AbstractString) = if !isempty(v)
        append!(out, rowrstrip.(columns(Any[k v], [9, max(4, w - 10)]; wrap = true,
                                        faces = [THEME.dim, Face()])))
    end
    wait_ = meta_waiting(st, it)

    if it.is_pr
        dec = it.review_decision
        head("reviews" * (isempty(dec) ? row("") :
                    "  " * faced(lowercase(replace(dec, "_" => " ")),
                                 dec == "APPROVED" ? THEME.settled :
                                 dec == "CHANGES_REQUESTED" ? THEME.blocked :
                                 THEME.waiting)))
        m = st.meta
        if m === nothing
            push!(out, faced(wait_ ? "  loading…" : "  —", THEME.dim))
        else
            # Somebody who cannot push is not a reviewer whose verdict counts,
            # and GitHub folds them into "+ 1 more reviewer". The same here,
            # under that line and dim, so a passer-by's approval does not read
            # as the green check it is not. The author answering in their own
            # threads is not one of them, as on GitHub.
            more = filter(r -> !r.push && r.login != it.author, m.reviews)
            review_row(r, face) = begin
                (col, mark) = rev_mark(r.state)
                "  " * faced(mark, something(face, col)) * " " *
                    rowfit(faced(rpad(r.login, 16), something(face, Face())), max(4, w - 6)) *
                    faced(string(first(when_str(r.at), 10), "  ", ago_str(r.at, at)), THEME.dim)
            end
            for r in m.reviews
                r in more || push!(out, review_row(r, nothing))
            end
            for who in vcat(m.requested, ["@" * t for t in m.teams])
                push!(out, "  " * faced("○", THEME.waiting) * " " *
                           rowfit(rpad(who, 16), max(4, w - 6)) * faced("requested", THEME.dim))
            end
            isempty(m.reviews) && isempty(m.requested) && isempty(m.teams) &&
                push!(out, faced("  nobody yet", THEME.dim))
            isempty(more) ||
                push!(out, faced(string("  + ", length(more), " more reviewer",
                                        length(more) == 1 ? "" : "s"), THEME.dim))
            for r in more
                push!(out, review_row(r, THEME.dim))
            end
        end
        it.unresolved > 0 &&
            push!(out, "  " * faced(string(it.unresolved, " unresolved thread",
                                           it.unresolved == 1 ? "" : "s"), THEME.waiting))
        push!(out, row(""))

        head("checks")
        c = st.checks
        if c === nothing
            push!(out, "  " * (isempty(it.ci) ? row(wait_ ? "loading…" : "—") :
                               faced(lowercase(it.ci), ci_color(it.ci))))
        else
            tally = Dict{String,Int}()
            for x in c.contexts
                k = uppercase(x.state)
                tally[k] = get(tally, k, 0) + 1
            end
            parts = Styled[faced(string(get(Dict("SUCCESS" => "✓", "FAILURE" => "✗",
                                   "ERROR" => "✗", "PENDING" => "…"), k, "·"), " ", n),
                                 ci_color(k))
                           for (k, n) in sort(collect(tally); by = first)]
            push!(out, "  " * (isempty(parts) ? faced("none", THEME.dim) : join(parts, "  ")))
        end
        push!(out, row(""))
    end

    if !isempty(it.labels)
        head("labels")
        for l in rowwrap(join(it.labels, ", "), max(8, w - 2))
            push!(out, "  " * faced(l, THEME.accent))
        end
        push!(out, row(""))
    end

    # How it got here, first: which search claimed the row - the filter axis
    # of the same name. A fact, so it sits with the facts; it was under
    # "tracking" beside `track`, where three rows read as three settings and
    # one was. The reason GitHub gave for a thread is not on the pane: it is
    # what `wl unread` prints as `why`, and what moved is the `why` here.
    kv("lane", it.lane)
    kv("author", it.author)
    sm = st.meta
    sm === nothing || isempty(sm.assignees) || kv("assignee", join(sm.assignees, ", "))
    # The branch, and where it is going, in the form `git` and `gh` take:
    # `owner/repo:branch` when the head lives in a fork, which the lanes do
    # not say and the metadata fetch does. An adopted branch has one, and the
    # default branch for its base; an issue has neither. A base that is not the repository's default
    # branch - `v1.x` on libuv, a backport branch anywhere - is the one fact
    # on this row worth a colour: it says where the change will *not* land.
    if !isempty(it.branch)
        fork = sm === nothing ? "" : sm.fork
        default = sm === nothing ? "" : sm.default
        offbase = !isempty(default) && !isempty(it.base) && it.base != default
        kv("branch", string(isempty(fork) ? "" : string(fork, ":"), it.branch) *
                     (isempty(it.base) ? row("") :
                      offbase ? " → " * faced(it.base, THEME.waiting) *
                                faced(string("  not ", default), THEME.dim) :
                      row(string(" → ", it.base))))
        # Its place in a stack, and what it is on: the pull request below it,
        # or at the bottom the branch the whole stack goes into.
        it.stack_size > 0 &&
            kv("stack", string(it.stack_pos, " of ", it.stack_size, " with base ",
                               it.stack_base > 0 ? string("#", it.stack_base) : it.base))
    end
    # How old it is and when it last changed at all. Both are on the item
    # already and neither was on screen, so the age of what you are reading had
    # to be guessed from the comment dates - and a pull request opened in 2022
    # reads very differently from one opened on Tuesday. To the minute and no
    # further: seconds are noise, and the zone is UTC everywhere in this
    # program, which is why it is not printed either. And how long ago that
    # was, beside it, since the subtraction was being done by the reader.
    #
    # `updated` is GitHub's own, so a label edit moves it. That is a different
    # fact from `moved_at` - somebody else's push, comment or review - and the
    # lists are ordered by that precisely because this one moves for things
    # nobody did. So both are said, the movement first and with what it was:
    # a row that sorts six days back while GitHub says two is otherwise a
    # puzzle with half its pieces off the screen. A light row has no
    # movement but `updated`, and says only that.
    kv("created", when_str(it.created, at))
    if !isempty(it.moved_at)
        what = last_moved_word(it)
        kv("moved", when_str(it.moved_at, at) *
                    (isempty(what) ? row("") : "  " * faced(what, THEME.dim)))
    end
    kv("updated", when_str(it.updated, at))
    kv("milestone", string(it.milestone,
                           isempty(it.milestone_due) ? "" : string("  (", it.milestone_due, ")")))
    # Fetched for this item when the cursor landed on it, and said the way the
    # merge prompt says it - `merge_note` reads `mergeStateStatus`, which is
    # finer than `mergeable`: behind, blocked, unstable. Loading until it has
    # arrived - which is after the rest of this pane, since it is the slow
    # answer and has a task of its own - and nothing at all once the pull
    # request is over.
    # With the CI beside it, the one repeat the row keeps: whether it can be
    # merged and whether it should be are read together, and the checks
    # section is a screen's worth of rows up on a pull request with labels.
    if it.is_pr && (isempty(it.state) || it.state == "OPEN")
        ms = st.metakey == it.url ? st.merge : nothing
        mwait = merge_waiting(st, it)
        ci = ci_word(it.ci)
        # A stack is a way to merge rather than a reason it cannot be, so it
        # is a warning and not the colour of a conflict.
        kv("mergeable", ms === nothing ? (mwait ? "loading…" : "") :
                        (ms.stack ? faced(merge_note(ms), THEME.waiting) :
                         ms.mergeable == "CONFLICTING" || ms.status == "DIRTY" ?
                             faced(merge_note(ms), THEME.blocked) : row(merge_note(ms))) *
                        (isempty(ci) ? row("") : "  " * faced(ci, THEME.dim)))
    end
    # The tags, only while each holds: the tag axis in the filter pane is
    # these same words. `edits` and `ready` are the word alone - what they
    # say is on the pane already, as the review decision, the unresolved
    # count, the checks and the labels; the sentence stays on the row for
    # `wl` and the filter. The other three say what is said nowhere else:
    # whose the last word is, that they pushed after your review, how long
    # the quiet has been.
    isempty(it.reply) ||
        kv("reply", faced(it.reply, THEME.waiting))
    isempty(it.review) ||
        kv("review", faced(it.review, THEME.waiting))
    # Only where `reply` is not already saying you were named.
    isempty(it.mentioned) || !isempty(it.reply) || kv("mentioned", it.mentioned)
    isempty(it.edits) || push!(out, faced("edits", THEME.waiting))
    isempty(it.ready) || push!(out, faced("ready", THEME.waiting))
    isempty(it.secondlook) ||
        kv("quiet", faced(it.secondlook, THEME.waiting))
    b = batch_of(st, it)
    b === nothing ||
        kv("draft", faced(string(b.n, b.n == 1 ? " comment" : " comments"), THEME.waiting) *
                    "  " * faced("c adds one \u00b7 A sends them", THEME.dim))
    if haskey(st.archived, it.url)
        a = st.archived[it.url]
        kv("archived", when_str(a, at) * "  " * faced("x takes it back out", THEME.dim))
    elseif !isempty(it.state) && it.state != "OPEN"
        # Whether you were the one who merged it, beside the state: a merge
        # you pressed the button for is not news, and the pane is where that
        # is read. That a merge you did not do is news is the `why` row's
        # under `local` - `unread: merged`. Nothing is offered here: filing
        # is `x`, which the footer names, and the same offer on every closed
        # row was a row of noise on the pane.
        kv("state", lowercase(it.state) *
                    (mergedbyme(it) ? "  " * faced("you merged it", THEME.dim) : row("")))
    end
    it.draft && kv("state", "draft")
    # A notice is closed on the axis, and is not closed: what it is, and why
    # GitHub said so, which it has nowhere else to say.
    if isnotice(it)
        kv("state", notice_word(it.notice) * "  " * faced("a notice \u00b7 e dismisses it", THEME.dim))
        kv("reason", replace(it.reason, "_" => " "))
    end
    push!(out, row(""))

    # What is written down about it, in `local.toml`: the block is the file's
    # block for this item, and the heading is the file's name.
    head("local")
    # Why it is in front of you, first: unread, and in a word each what has
    # moved since you read it - a comment, a push, a review, newest first -
    # which `seen_of` says with the stamp and the list says with the bold and
    # neither says in words; or read. What moved and nothing standing: the
    # reason GitHub gave for a thread ("you were mentioned") and an adopted
    # branch's standing stood after it for a day, and are facts about the
    # item, which the pane says above - the lane, the author, the branch.
    seen, words = seen_of(it, marks), moved_words(it, marks)
    kv("why", seen === :unread ?
              (isempty(words) ? "unread" : string("unread: ", join(words, ", "))) : "done")
    # By the command's own word. What the level means is the command's help;
    # said here it wrapped the row on every item, and `;` is the key for it.
    # And below the level, when the clock cannot hear what it asks for: a row
    # only `/notifications` reaches, which no push or draft marked ready
    # moves (`foreign`). Said dim, as a fact beside the setting, and short
    # enough not to wrap: the repository is on the pane already, and which
    # one is not polled is the whole of the fix.
    isnotice(it) || kv("track", foreign(it, st.polled) ?
                                row(it.track) * faced(" \u00b7 foreign, not polled", THEME.dim) :
                                it.track)
    # When it wakes, while it is asleep; once the snooze has gone, that
    # there was one, and whether it woke or was cleared by hand
    # (`last_snooze`, which outlives the snooze) - the one place the wake's
    # time is on screen. Marks read off `local.toml` rather than anything
    # the refresh decided, so a snooze that ran out at lunch says so here
    # before the next refresh. That a row is unread under its snooze is the
    # `why` row's, with what moved.
    if asleep(it, marks)
        kv("snoozed", "until " * when_str(st.wakes[it.url], at))
    elseif haskey(st.snoozes, it.url) || haskey(st.wakes, it.url)
        # Off the snooze itself where one is still on file and woken - typed
        # by hand, and no refresh has written it down yet.
        wk = get(st.snoozes, it.url, get(st.wakes, it.url, ""))
        kv("snoozed", wk <= marks.now ? "woke " * when_str(wk, at) :
                      "until " * when_str(wk, at) * "  " * faced("cleared", THEME.dim))
    end
    if !isempty(it.note)
        push!(out, faced("note", THEME.dim))
        for l in rowwraplines(it.note, max(8, w - 2))
            push!(out, "  " * l)
        end
    end
    # A session is its own record that something is running: named after the
    # item, so nothing has to be stored to know it is there.
    # Matched on the item a session was tagged with, not on its name: the name
    # is built from a worktree this pane would have to run `git` to work out,
    # and it redraws per frame.
    # The bell is the agent's: it rang at the end of a turn or at a question,
    # with nobody looking, and `T` is what clears it.
    # One whose child has gone says `exited`, shell or agent: the pane is kept
    # with what it said until `t` or `T` has opened it and `q` there closed
    # it, and nothing is running in it, whatever the heading says of the rest.
    # And, beside them, what is running in the copy `t` or `T` would open in
    # that is some other item's (`taken_in`): the key takes it over, and an
    # empty `running` read as nothing running when another item's agent was
    # in the very copy `T` was about to land in (2026-09-22).
    # Each with its pane's title where the child set one: an agent's is its
    # conversation's topic, or that it is `/cleared` with none (`title_words`).
    # No key after it: `t` and `T` are on the help, and a hint at the end of
    # the line was what the title's end was cut for.
    # Whose a session is is its tag, which the last `t` or `T` into it wrote:
    # read off the sessions as they are now, not as the metadata found them,
    # or a `T` that took one over left it listed as the other item's.
    live = [r for r in st.sessions if r.item == it.ref]
    taken = st.metakey == it.url ? taken_in(it, st.itemcopy, st.sessions) : Session[]
    if !isempty(live) || !isempty(taken)
        push!(out, faced("running", THEME.dim))
        for r in sort(live; by = x -> x.kind)
            agent = r.kind == "agent"
            words = title_words(agent ? :agent : :shell, r.title)
            wait_ = r.dead ? faced("exited", THEME.waiting) :
                    agent && r.bell ? faced("waiting on you", THEME.waiting) : row("")
            push!(out, rowfit("  " * (agent ? "agent" : "shell") *
                              (isempty(wait_) ? row("") : "  " * wait_) *
                              (isempty(words) ? "" : (isempty(wait_) ? "  " : " · ") * words),
                              w))
        end
        # Whose, in the colour of something waiting on a decision, and then
        # what it is doing; the questions `t` and `T` ask say the rest.
        for r in sort(taken; by = x -> x.kind)
            agent = r.kind == "agent"
            words = title_words(agent ? :agent : :shell, r.title)
            push!(out, rowfit("  " * (agent ? "agent" : "shell") * "  " *
                              faced(string(r.item, "'s"), THEME.waiting) *
                              (isempty(words) ? "" : " · " * words), w))
        end
    end
    while !isempty(out) && isempty(strip(String(last(out))))
        pop!(out)
    end
    out
end
