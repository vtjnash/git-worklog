# Unread tracking, replacing per-event email notification.
#
# Email's real value here is one bit per thread: have you seen it. Everything
# else it carries - titles, bodies, who spoke - GitHub can answer live, so none
# of it is stored. The only persisted state is the done stamp in `local.toml`:
# per item, the timestamp you have seen up to. That is precisely the bit an
# inbox was providing and the one thing that cannot be re-derived from GitHub -
# and it is a fact about the whole corpus, which is why it lives there and not
# here. What this module owns is the poll: the cursors, and what moved.
#
# Finding what is unread costs one query per repo: `issues?since=` returns every
# item touched in the window, with its `updated_at` and comment count already in
# the payload. Comment bodies are fetched only when you ask to read one.
#
# This is the half of the fetch that is plain REST, through `rest` in gh.jl.
# It pages by `page=` and never by following Link headers - see `api_paged`.
module Events

# cache.jl is included into the parent before this file.
import ..cache_get, ..cache_put, ..cache_drop
import ..gh_graphql, ..rest, ..token, ..ApiError, ..TOKEN_FILE, ..GH_TOKEN, ..uri_escape

using Dates, Printf, OrderedCollections
import JSON

using ..Worklog: ROOT, datapath, stamp, ts, json_dumps, write_atomic
# The seen bit itself is the corpus's, not the poll's - see `marks.jl`.
using ..Worklog: load_done, mark_unread, nz, report, warning
using ..Worklog: jstr, jint, jbool, jobj, jlist, jnodes, jpath, jdict, jstrs, jfloat, asdict, anylist
import ..Worklog

"Overridable for the same reason `TOKEN_FILE` is. Empty means `data/notifications.token`."
const PAT_FILE = Ref("")
const _PAT = Ref{Any}(nothing)
patfile() = isempty(PAT_FILE[]) ? datapath("notifications.token") : PAT_FILE[]

"""Is this a GitHub App token - a user-to-server `ghu_` or an installation
`ghs_`? Those are the two `/notifications` refuses: 403 "not accessible by
integration", and the endpoint is missing from the App permissions list rather
than denied by it. `ghp_`, `gho_` and `github_pat_` are a person's."""
app_token(t::AbstractString) = startswith(t, "ghu_") || startswith(t, "ghs_")

"""
    pat() -> (token, source), or nothing

The token the notifications source polls with, and where it came from, or
`nothing` when there is none - in which case that source is skipped and every
other one polls as before.

`token()` first: off the sandbox, `gh auth token` is the `gho_` token `gh auth
login` keeps, whose `repo` scope carries notifications access, and there is
nothing to set up. What `token()` must not be followed into is the sandbox
file, which holds a GitHub App user token that cannot read the endpoint - and
that is told by the token, not by the rung: `app_token`. When it is one, or
`token()` finds nothing, `data/notifications.token` is read instead - one
line, gitignored, a token that is *yours*: a classic PAT with the
`notifications` scope, or that same `gho_` token copied in. Not something to
put on a machine where somebody else can read the file; a sandbox is exactly
that, and there the source is simply skipped. Measured 2026-09-13 with the
`gho_` token.
"""
function pat()
    _PAT[] === nothing || return _PAT[]
    t, src = try
        token()
    catch e
        e isa ApiError || rethrow()
        ("", "")
    end
    if isempty(t) || app_token(t)
        f = patfile()
        isfile(f) || return nothing
        t, src = String(strip(read(f, String))), f
        isempty(t) && return nothing
    end
    # Not checked against `/user` here: a bad one is reported by the poll, as
    # `FAILED: HTTP 401`.
    _PAT[] = (t, src)
end

"""
    server_now() -> DateTime

GitHub's now, off the `Date` header of a request that costs nothing. The
header is whole seconds, and taken against nothing local: this is the instant
as GitHub would write it, for the stamps that will be compared against ones
GitHub wrote. See `utcnow` for which those are.
"""
function server_now()
    _, date = rest("GET", "/rate_limit")
    d = Worklog.http_date(date)
    d === nothing && throw(ApiError("no Date header on /rate_limit"))
    d
end

"""One request, one page. Always returns a vector, as the Python `_get` did.

`auth` is the token when it is not `token()`'s, so the one endpoint the
sandbox token cannot reach can be asked with the one that can - see `pat` -
rather than through a second copy of this.
"""
api_get(endpoint::AbstractString; params = Dict{String,Any}(), auth = nothing) =
    api_get_dated(endpoint; params = params, auth = auth)[1]

"""
    api_get_dated(endpoint; params, auth) -> (rows, started)

`api_get`, and a lower bound on GitHub's time when the request *began*:
`started`, a `DateTime`, or `nothing` if the response carried no `Date`.

The `Date` header is when the server generated the response - the request's
end, not its start - so the start is bounded from below by that less the
request's own length, which is a duration off the monotonic clock and so
needs no agreement between any two clocks, less one second for the header's
truncation. It is what a
windowed source's cursor is set from, see `sync!`: the instant before which
everything the page shows was already true. It used to be a `/rate_limit`
request made beforehand for its header alone, one per poll; this is the same
bound off the page itself, tighter by the request's own length.
"""
function api_get_dated(endpoint::AbstractString; params = Dict{String,Any}(), auth = nothing)
    # The monotonic clock: a length of time, not a time of day, and the wall
    # clock is not one - NTP steps it, a resumed VM lands wherever the host
    # says - so measured on the clock that cannot run backwards.
    t0 = time_ns()
    v, date = rest("GET", endpoint; params = params, tok = auth)
    elapsed = (time_ns() - t0) / 1e9
    d = Worklog.http_date(date)
    started = d === nothing ? nothing :
              d - Millisecond(round(Int, 1000 * elapsed)) - Second(1)
    (v isa Vector{Any} ? v : v isa AbstractVector ? anylist(v) : Any[v], started)
end

"""Page explicitly rather than by following Link headers.

GitHub.jl's `issues` (and `gh api --paginate`) walk `Link: rel="next"` over a list
that is being reordered underneath them. With the default descending
`sort=updated`, an item touched mid-walk jumps to page 1 and shifts a whole page
past the cursor, so entries are silently dropped: the same query returned 168
items on one attempt and 612 on the next. Ascending order is stable for a
`since` window - a concurrent update moves an item toward the end, which can
duplicate but never skip - and explicit paging plus a short-page stop makes the
walk deterministic. Dedupe by id to absorb the duplicates that ordering allows.

That is why this asks one page at a time rather than following the links:
correctness beats the convenience.

`confirm` asks an empty first page twice more, a second apart, before
believing it; see below. Off for the reads of one item - its comments, its
reviews - where empty is the usual answer and a wrong one is a thread drawn
without them until the next read: on, a pull request with no review comments
took two and a half seconds longer to open and to `R`, twice where it had no
comments either (libuv#5287, 5.7s, 2026-10-01).
"""
function api_paged(endpoint::AbstractString; params = Dict{String,Any}(),
                   per_page::Int = 100, max_pages::Int = 60, auth = nothing,
                   started = Ref{Any}(nothing), confirm::Bool = true)
    out, seen = Any[], Set{Any}()
    for page in 1:max_pages
        rows, st = api_get_dated(endpoint; auth = auth, params = merge(params, Dict{String,Any}(
            "per_page" => per_page, "page" => page)))
        # The first request's bound is the walk's: everything any page shows
        # was already true before it; see `api_get_dated`.
        page == 1 && (started[] = st)
        for r in rows
            k = something(get(r, "id", nothing), get(r, "url", nothing), page)
            if !(k in seen)
                push!(seen, k)
                push!(out, r)
            end
        end
        if isempty(rows) && page == 1 && confirm
            # An empty first page has been observed spuriously, and the
            # short-page stop below then reports the whole repo as having no
            # activity: unread went 781 -> 170 with no error. A genuinely empty
            # result is stable, so confirm it before believing it. Reassign
            # `rows` rather than looping, so a successful retry's page is still
            # collected below.
            for _ in 1:2
                sleep(1)
                rows = api_get(endpoint; auth = auth, params = merge(params,
                    Dict{String,Any}("per_page" => per_page, "page" => 1)))
                isempty(rows) || break
            end
            isempty(rows) && break
        end
        length(rows) < per_page && break
    end
    out
end

"""
    walk_updated(page, since; per_page, max_pages) -> rows

Walk a window ascending by `updated_at`, cut by stamp and not by offset.

`page(floor, n)` is page `n` of the rows updated at or after `floor`, in
ascending order, `per_page` long. The walk asks page one from `since`, and
then page one again from the `updated_at` of the newest row it has, and so
on: the boundary is a stamp the walk holds, and a row that moves cannot move
it. What moves is exactly the case `api_paged`'s docstring covers only half
of: an item updated mid-walk goes to the end - which is fine when it was
behind the cursor, it is read there - but one *already read* on an earlier
page goes to the end too, and the unread rows behind it shift up one, so the
first row of the next page lands on a page already read. Its `updated_at` is
old, from before the poll began, and the next poll's `since` is past it: a
row lost for good. With the boundary a stamp, the mover is simply read again
past it, and nothing else shifts.

The ask is at-or-after, so a tie on the second is never stepped past; a row
read twice keeps its *later* reading, which is the mover's new stamp. A page
that makes no progress - every row on it in the floor's own second - is
drained by offset from that floor, page two on, until a row past the second
appears, and the walk goes on from there. That drain is the one place an
offset is still walked, and it has the offset's hole in miniature: a row of
that second updated *while its second is being paged* leaves it - and is read
again at the end, past the floor - but the rows after it shift up one, and
the row that crosses the page boundary is not read. It takes a hundred rows
touched in one second and one of them touched again within the second the
drain takes; the row lost is the one that did *not* move, and it is seen
again only if it moves again, or if its second is still inside the next
poll's overlap.

The spurious empty first page `api_paged` retries is retried here too.
"""
function walk_updated(page, since::AbstractString; per_page::Int = 100, max_pages::Int = 60,
                      started = Ref{Any}(nothing), cut = Ref(false))
    out, seen = Any[], Dict{Any,Int}()
    # `page` answers rows, or `(rows, started)`; the first request's bound is
    # the walk's.
    function ask(floor_, n)
        a = page(floor_, n)
        a isa Tuple || return a
        started[] === nothing && (started[] = a[2])
        a[1]
    end
    take!(rows) = begin
        last_ = ""
        for r in rows
            last_ = max(last_, String(get(r, "updated_at", "")))
            k = something(get(r, "id", nothing), get(r, "url", nothing), length(out) + 1)
            i = get(seen, k, nothing)
            if i === nothing
                push!(out, r)
                seen[k] = length(out)
            else
                out[i] = r          # read again, later: the newer reading
            end
        end
        last_
    end
    floor_ = String(since)
    pages = 0
    # A walk that runs out of pages has seen everything up to its floor and
    # nothing past it - in ascending order the floor is the newest stamp done
    # - so the bound it answers with is the floor and not the walk's start:
    # a cursor at the start would step past every unread row beyond the cut,
    # for good. Until 2026-09-14 the cursor was the newest row seen, which
    # resumed a cut walk by construction; this keeps that for the cut case.
    cut!() = begin
        cut[] = true
        f = ts(floor_)
        f === nothing || (started[] = started[] === nothing ? f : min(started[], f))
        out
    end
    while pages < max_pages
        rows = ask(floor_, 1)
        pages += 1
        if isempty(rows) && isempty(out)
            # An empty first page has been observed spuriously, and believed,
            # it reports the whole window as having nothing in it: unread went
            # 781 -> 170 with no error. A genuinely empty result is stable, so
            # confirm it before believing it.
            for _ in 1:2
                sleep(1)
                rows = ask(floor_, 1)
                isempty(rows) || break
            end
        end
        last_ = take!(rows)
        length(rows) < per_page && return out
        if last_ <= floor_
            # The whole page is the floor's own second: page on from it by
            # offset until a row past that second appears.
            n = 2
            while pages < max_pages
                rows = ask(floor_, n)
                pages += 1
                last_ = take!(rows)
                (length(rows) < per_page || last_ > floor_) && break
                n += 1
            end
            length(rows) < per_page && return out
            last_ > floor_ || return cut!()
        end
        floor_ = last_
    end
    cut!()
end

"""One page of one issue search: the items and the total. Returns
`(items, total_count)`.

Search is the only way to ask about a whole owner at once, and it needs
`is:issue` or `is:pull-request` - a query with neither is a 422. It is capped at
1000 results, which `total` is reported for so the caller can say when a window
is too wide rather than silently seeing part of it. Ascending by update, and
walked by `walk_updated`, for the reason given there.
"""
function search_page(q::AbstractString, page::Int; per_page::Int = 100)
    ds, st = api_get_dated("/search/issues"; params = Dict{String,Any}(
        "q" => String(q), "per_page" => per_page, "page" => page,
        "sort" => "updated", "order" => "asc"))
    d = first(ds)
    (get(d, "items", Any[]), get(d, "total_count", 0), st)
end

"""Every item `q` matches updated after `since`, walked by stamp; and the
total the first page reported."""
function search_issues(q::AbstractString, since::AbstractString; per_page::Int = 100,
                       started = Ref{Any}(nothing), cut = Ref(false))
    total = Ref(0)
    rows = walk_updated(since; per_page = per_page, max_pages = 10, started = started,
                        cut = cut) do floor_, n
        items, t, st = search_page(string(q, " updated:>=", floor_), n; per_page = per_page)
        n == 1 && floor_ == since && (total[] = t)
        (items, st)
    end
    (rows, total[])
end

"""Split the configured entries into the two kinds of source.

`(explicit, owners, bad)`: repos to poll by name, owners to sweep with a search,
and anything shaped like a pattern that is not `owner/*`, which is reported
rather than guessed at.
"""
function event_sources(repos::Vector{String})
    explicit = [String(r) for r in repos if !occursin('*', r)]
    owners = unique([String(first(split(r, '/'))) for r in repos if endswith(r, "/*")])
    bad = [String(r) for r in repos if occursin('*', r) && !endswith(r, "/*")]
    (explicit, owners, bad)
end

"""Every repo you watch on GitHub, as `owner/name`.

Not a source, and deliberately: this prints a list to paste rather than feeding
the events lane directly. A watch list is a record of what you were once
interested in, and a repo you stopped caring about would come back on every
refresh because you never got round to unwatching it. `config.toml` stays the
statement of what is tracked.
"""
subscriptions() = sort!(String[jstr(r, :full_name, "") for r in api_paged("/user/subscriptions")])

"""The repositories watched on github.com, as a set, cached for a day: every
notifying event on one of these should reach the notifications source, which
is what makes a polled row that moved with no thread behind it a signal. An
answer that fails is an empty set - no signal, rather than a wrong one."""
function watched_repos()
    hit = cache_get("watched", 86_400.0)
    hit === nothing || return Set{String}(String(x) for x in hit[1])
    out = try
        subscriptions()
    catch e
        e isa ApiError || rethrow()
        return Set{String}()
    end
    cache_put("watched", out)
    Set{String}(out)
end

"""Repos of `owner` that are forks of somebody else's project.

Issue search has no fork qualifier, so telling them apart takes a listing of the
owner's repos - one request, cached for a day, since repos are created about
that often. It is not a saving either way: a glob is two searches whatever the
repo count. It is a noise control, and `vtjnash/*` is two hundred repos of which
171 are forks, where an issue somebody filed on a fork of their own project is
not work of yours.

**Unknown is not a fork.** A listing that fails, a repo private to the owner, a
repo created since the entry was cached - all of them keep their items. This
only ever hides things, and a noise control that guesses wrong hides work.
"""
function owner_forks(owner::AbstractString)
    key = string("forks:", owner)
    hit = cache_get(key, 86_400.0)
    hit === nothing || return Set{String}(String(x) for x in hit[1])
    out = String[]
    try
        for r in api_paged("/users/$owner/repos";
                           params = Dict{String,Any}("type" => "owner"))
            get(r, "fork", false) === true && push!(out, String(r["full_name"]))
        end
    catch e
        e isa ApiError || rethrow()
        return Set{String}()      # not cached: unknown now is not unknown forever
    end
    cache_put(key, out)
    Set{String}(out)
end

"`owner/name` out of a search result, which names the repo only by its API url."
function item_repo(@nospecialize(r))
    u = jstr(r, :repository_url, "")
    p = split(u, "/repos/")
    length(p) < 2 ? "" : String(p[end])
end

"""Whether a glob keeps the owner's forks. It does unless told otherwise.

Keeping them is the free direction. The sweep is the same one REST search either
way and spends no GraphQL points at all - those go on the refresh lanes in
`gh.jl` - while *skipping* them is what adds a request, one repo listing per
owner per day to tell which repo is which. So the noise control is the opt-in
side, and a config that says nothing pays nothing.
"""
keep_forks(cfge) = get(cfge, "include_forks", true) !== false

"""Drop the search results that came from a fork.

Off the item and not off the source, the same way the repo is: a glob covers
many repos and only the row knows which one it came from.
"""
drop_forks(rows, forks::Set{String}) =
    isempty(forks) ? rows : [r for r in rows if !(item_repo(r) in forks)]

"""The accumulated inbox: `cursors`, `polled`, `items`, and `noticed`, the
threads the poll has made into notices (`sync!`).

One part of `fetched.json`, because that is what it is: `cursors` is how far
each source has been polled, `polled` is when it was last asked, and `items` is
everything the poll has seen. All of it comes back from GitHub on the next
`wl refresh` - the cursors reset to `backfill_days` and the rows arrive again -
which is the whole test for which half of `data/` a thing belongs in.
"""
function load_inbox()
    d = Dict{String,Any}("cursors" => Dict{String,String}(), "polled" => Dict{String,String}(),
                         "failed" => Dict{String,String}(),
                         "noticed" => Dict{String,String}(),
                         "items" => Dict{String,Any}())
    raw = Worklog.fetched("inbox")
    raw === nothing && return d
    try
        # `noticed` is the threads the poll has made into notices, by id, at
        # the stamp it made them at; see `sync!`. Every value in these four
        # is a string, or the file is damaged.
        for k in ("cursors", "polled", "failed", "noticed")
            part = d[k]::Dict{String,String}
            for (kk, vv) in jdict(raw, Symbol(k))
                part[kk] = vv::String
            end
        end
        items = d["items"]::Dict{String,Any}
        for (kk, vv) in jdict(raw, :items)
            items[kk] = vv isa JSON.Object{String,Any} ? OrderedDict{String,Any}(vv) :
                                                         OrderedDict{String,Any}(asdict(vv))
        end
        # What the poll is waiting on from the notifications, and since when
        # the ask has been wide; see `expect!`.
        ex = jdict(raw, :expect)
        isempty(ex) ||
            (d["expect"] = Dict{String,Any}(kk => asdict(vv) for (kk, vv) in ex))
        w = jstr(raw, :wide)
        w === nothing || (d["wide"] = w)
    catch
        # A damaged inbox is an empty one: the cursors reset to now, which loses
        # a poll's worth of history rather than every future poll.
    end
    d
end

"""Put it back, and only it.

A fresh read of the file first, because a poll is several HTTP requests long and
`R` runs a refresh in a subprocess while the browser is open: carrying the
`items` this process read a minute ago back over the ones that landed in the
meantime is exactly the race that is worth not having.
"""
save_inbox(d) = Worklog.put_fetched!("inbox", d)

"""The inbox row for one issue or pull request, as the REST list endpoints
return it - `/repos/o/r/issues?since=`, a search hit, or one `GET
/repos/o/r/issues/N`. Off the item, not off the source: a glob covers many
repos and only the item knows which one it came from.
"""
function issue_row(r, login)
    url = String(r["html_url"])
    who = get(something(get(r, "user", nothing), Dict{String,Any}()), "login", nothing)
    OrderedDict{String,Any}(
        "url" => url, "repo" => item_repo(r), "number" => r["number"],
        "title" => r["title"],
        "is_pr" => haskey(r, "pull_request"),
        "state" => r["state"],
        "author" => who,
        "created" => get(r, "created_at", nothing),
        "updated" => r["updated_at"],
        "comments" => get(r, "comments", 0),
        "labels" => [l["name"] for l in get(r, "labels", ())],
        "mine" => who == login)
end

"""
    thread_subject(t) -> (path, url, repo, number, is_pr), or nothing

Where a notification thread points. `subject.url` is an API url -
`/repos/o/r/issues/N` or `/repos/o/r/pulls/N` - and `nothing` is every
subject that is not a row of the corpus: a Discussion, a Release, a Commit, a
CheckSuite, a RepositoryVulnerabilityAlert, each of which is a notice
instead (`notice_row`). `path` is the issue endpoint for
both kinds, which is the shape `issue_row` reads and the one the repo polls
already return.
"""
function thread_subject(t)
    s = get(t, "subject", nothing)
    s === nothing && return nothing
    kind = String(get(s, "type", ""))
    kind in ("Issue", "PullRequest") || return nothing
    m = match(r"^https://api\.github\.com/repos/([^/]+/[^/]+)/(?:issues|pulls)/(\d+)$",
              String(something(get(s, "url", nothing), "")))
    m === nothing && return nothing
    repo, n = String(something(m[1])), parse(Int, something(m[2]))
    is_pr = kind == "PullRequest"
    (path = "/repos/$repo/issues/$n",
     url = "https://github.com/$repo/$(is_pr ? "pull" : "issues")/$n",
     repo = repo, number = n, is_pr = is_pr)
end

"""
    thread_row(t, login; fetch) -> row, or nothing

The inbox row for a notification thread. A thread carries less than a poll's
row does - no state, no author, no labels, no comment count - so it is filled
in with one `GET` of its subject, through `fetch`: that is what makes a closed
thing that stirred a `done` row rather than one that reads as open, and at a
few dozen threads a day on a 5000-an-hour budget it is nothing. Every thread,
not only one whose url is new to the inbox - it was the latter until
2026-09-14, and a thread merged over a poll's row without the fetch carried
its delivery time as `updated` over the poll's event time, the two clocks
this docstring's last paragraph is about.

What the thread contributes is `updated`, `lane` and `reason`. `unread`
and `last_read_at` are never read: the cursor is ours and the done stamp is
ours, and adopting GitHub's would undo the property the whole lane exists for.

**`updated` is the subject's clock once the subject has been fetched**, and
the thread's only until then. A thread's `updated_at` is when GitHub
*delivered* it, 2 to 46 seconds after the event; the repo poll writes the
subject's `updated_at`, the event itself. Two clocks for one event on one url
is a row read between them coming back unread - the poll's row read at R, the
thread landing at R + 20 with a later time - so the fetched row takes the
subject's time, which is what the poll would have written. The source's cursor
is untouched by this: it is read off the raw thread, in `sync!`.

A `fetch` that fails leaves the thin row - the thread is still shown, only
with less on it - and `fetch = nothing` asks for the thin row outright.
"""
function thread_row(t, login; fetch = path -> api_get(path; auth = pat()[1]))
    sub = thread_subject(t)
    sub === nothing && return nothing
    reason = String(get(t, "reason", ""))
    row = OrderedDict{String,Any}(
        "url" => sub.url, "repo" => sub.repo, "number" => sub.number,
        "title" => String(get(t["subject"], "title", "")),
        "is_pr" => sub.is_pr,
        "updated" => String(t["updated_at"]),
        # The thread's own stamp, kept apart from `updated` - which becomes
        # the subject's below - because it is the *delivery* time, and the
        # poll's witness is measured against it; see `expect!`.
        "notified" => String(t["updated_at"]),
        "lane" => "notifications", "reason" => reason)
    fetch === nothing && return row
    issue = try
        first(fetch(sub.path))
    catch e
        e isa ApiError || rethrow()
        nothing
    end
    issue === nothing && return row
    full = merge!(issue_row(issue, login), row)
    u = get(issue, "updated_at", nothing)
    isempty(something(u, "")) || (full["updated"] = String(u))
    full
end

"""
    notice_row(t) -> (; key, id, at, fields), or nothing

A notification thread that is not an issue or pull request - a Release, a
Discussion, a Commit's comment, a CheckSuite or WorkflowRun, a Dependabot
alert, a repository invitation - as the `local.toml` block that stands for
it while it is unread: a **notice**. Keyed `notice:<id>` by the thread's id,
which is stable across the thread's re-notifications, so a thread that
notifies again while its block stands updates it in place.

Everything in the block is on the thread; no request is made for one.
`nothing` for an issue or a pull request, which is `thread_row`'s, and for a
thread with no id or no stamp, which could not be told apart from the next.
"""
function notice_row(t)
    s = get(t, "subject", nothing)
    s === nothing && return nothing
    kind = jstr(s, :type, "")
    kind in ("Issue", "PullRequest") && return nothing
    id = String(string(nz(get(t, "id", nothing), "")))
    at = jstr(t, :updated_at, "")
    (isempty(id) || isempty(at)) && return nothing
    repo = notice_repo(t)
    fields = Pair{String,Any}[
        "type" => kind, "repo" => repo,
        "title" => jstr(s, :title, ""),
        "reason" => jstr(t, :reason, ""),
        "at" => at, "web" => notice_web(kind, repo, s)]
    (key = string("notice:", id), id = id, at = at, fields = fields)
end

"The repository a thread is in: its `repository`, else off `subject.url`."
function notice_repo(t)
    r = get(t, "repository", nothing)
    n = r === nothing ? nothing : get(r, "full_name", nothing)
    n === nothing || return String(n)
    s = get(t, "subject", nothing)
    u = s === nothing ? "" : String(something(get(s, "url", nothing), ""))
    m = match(r"^https://api\.github\.com/repos/([^/]+/[^/]+)", u)
    m === nothing ? "" : String(something(m[1]))
end

"""Where a notice is read on github.com. A commit by its sha, and at the
comment when `latest_comment_url` names one; a discussion by its number.
A release, the checks, the alerts, an advisory and an invitation at the
repository's page for them: a release's url is an API id, and its page is
by tag, which the thread does not carry; the rest have `null`. Anything
else at the repository. Measured 2026-09-26 on 67 threads of four types."""
function notice_web(kind::AbstractString, repo::AbstractString, s)
    isempty(repo) && return "https://github.com/notifications"
    base = string("https://github.com/", repo)
    if kind == "Commit"
        m = match(r"/commits/([0-9a-f]+)$", String(something(get(s, "url", nothing), "")))
        m === nothing && return string(base, "/commits")
        c = match(r"/comments/(\d+)$", String(something(get(s, "latest_comment_url", nothing), "")))
        return string(base, "/commit/", m[1], c === nothing ? "" : string("#commitcomment-", c[1]))
    end
    if kind == "Discussion"
        m = match(r"/discussions/(\d+)$", String(something(get(s, "url", nothing), "")))
        return string(base, "/discussions", m === nothing ? "" : string("/", m[1]))
    end
    kind == "Release" ? string(base, "/releases") :
    kind in ("CheckSuite", "WorkflowRun") ? string(base, "/actions") :
    kind in ("RepositoryVulnerabilityAlert", "RepositoryDependabotAlertsThread") ?
        string(base, "/security/dependabot") :
    kind == "RepositoryAdvisory" ? string(base, "/security/advisories") :
    kind == "RepositoryInvitation" ? string(base, "/invitations") : base
end

"""Which notification `reason`s name *you* - as against `subscribed`, which is
the repository being watched. Shared with the refresh, whose `involved` is
this: what is brought into the corpus with its bundle on first sight."""
involved_reason(reason) = !(reason in (nothing, "", "subscribed"))

"""Why this row counts as a mention of you, or `""`: GitHub's `reason` saying
you, or a team you are in, were named.

**A latch, not a reading of the reason.** The `reason` is the thread's latest
notification's, so a comment after the mention turns it into `comment`. That
row was still a mention - the GitHub app's own "mentioned" list forgets it,
and this does not. So the sentence is written onto the row the first time it
is true (`latch_mention!`) and carried from then on: by the merge in `sync!`
here, and by `thread_facts!` and `derive!` in the refresh. A thread the browser
has read can set it too, off an `@you` in the comments (`thread_mention`)."""
function mention_words(@nospecialize(row))
    reason = jstr(row, :reason, "")
    reason in ("mention", "team_mention") || return ""
    when = first(something(jstr(row, :notified), jstr(row, :updated, "")), 10)
    string(reason == "mention" ? "notified: named you" : "notified: named your team",
           isempty(when) ? "" : string(", ", when))
end

"Set `mentioned` on an inbox row from its reason, unless it is already set."
function latch_mention!(row)
    isempty(jstr(row, :mentioned, "")) || return row
    why = mention_words(row)
    isempty(why) || (row["mentioned"] = why)
    row
end

"""
    commented_since(repo, since) -> Set{Int}, or nothing

The numbers of the issues and pull requests of `repo` with a comment, or a
review comment, made or edited since `since`: the repository's two comment
lists, `/issues/comments` and `/pulls/comments`, each walked by stamp as the
issue list is - one request each for a poll's window, against one timeline
per row. `nothing` when either ask fails or is cut short: unknown is not
quiet, and `quiet_closed` keeps every row on it.
"""
function commented_since(repo::AbstractString, since::AbstractString)
    out = Set{Int}()
    # The two lists asked together: each is seconds on GitHub's side, and
    # neither depends on the other.
    asks = map((("issues", :issue_url), ("pulls", :pull_request_url))) do (kind, key)
        cut = Ref(false)
        t = @async walk_updated(since; cut = cut) do floor_, n
            api_get_dated("/repos/$repo/$kind/comments"; params = Dict{String,Any}(
                "since" => floor_, "sort" => "updated", "direction" => "asc",
                "per_page" => 100, "page" => n))
        end
        (key, cut, t)
    end
    # Both are waited for before either is judged, so a failure on one does
    # not return with the other still in the air.
    unknown = false
    for (key, cut, t) in asks
        rows = try
            waited(t)
        catch e
            e isa ApiError || rethrow()
            unknown = true
            continue
        end
        cut[] && (unknown = true; continue)
        for c in rows
            m = match(r"/(\d+)$", jstr(c, key, ""))
            m === nothing || push!(out, parse(Int, something(m[1])))
        end
    end
    unknown ? nothing : out
end

"""
    quiet_closed(label, rows, since, items, commented) -> rows

The repo poll's rows, with a closed thing's stir that nothing counts taken
out. `/issues?since=` returns every item whose `updated_at` moved and never
why, and `updated_at` moves for a label, a title, a branch: on 2026-10-15 a
sweep deleting the head branches of 29 pull requests closed months before -
`head_ref_deleted`, which notifies nobody and is in no key of the wake table
- arrived as 29 light rows, each unread on `updated` because a light row has
no wake table to say otherwise, while the eleven of them the corpus already
had kept their stamps. The list row cannot tell a branch deletion from a
comment; the repository's comment lists can, in two requests for the window
(`commented_since`) rather than one timeline per row.

A row **closed before the ask** - `closed_at` under `since`, so the close
itself is not the news - with no comment on it since the ask moved in some
way the table does not count. It is *carried*: its `updated_at` put back to
the inbox's, so the merge in `sync!` writes nothing newer and whatever was
unread on it stays exactly as unread; one the inbox has never seen is
dropped, there being nothing to say about it. A row open, or closed inside
the window, or commented on, passes through as it came, and so does every
row when `commented` answers `nothing`: unknown is not quiet. `commented` is
asked once, and only when a row needs it, so a poll with no such row costs
what it did. A review on a closed pull request with no comment in it is the
one key of the table this cannot see; it has not been seen to happen.
"""
function quiet_closed(label::AbstractString, rows, since::AbstractString, items::AbstractDict,
                      commented)
    out = Any[]
    asked = nothing          # until a row needs it; then the set, or `missing`
    carried = dropped = 0
    for r in rows
        closed = jstr(r, :closed_at, "")
        if jstr(r, :state, "") == "closed" && !isempty(closed) && closed < since
            asked === nothing && (asked = something(commented(), missing))
            if asked !== missing && !(jint(r, :number, 0) in asked)
                old = get(items, jstr(r, :html_url, ""), nothing)
                was = old === nothing ? "" : jstr(old, :updated, "")
                if isempty(was)
                    dropped += 1
                    continue
                end
                r = Dict{String,Any}(asdict(r))
                r["updated_at"] = was
                carried += 1
            end
        end
        push!(out, r)
    end
    carried + dropped == 0 ||
        @printf(report(), "    %-24s %d closed with no comment since: %d carried, %d dropped\n",
                label, carried + dropped, carried, dropped)
    out
end

"""How far behind its cursor each kind of source is asked from; see `sync!`.

Five minutes for REST since 2026-09-14, from one: the cursor became the
walk's own start, so this is the *whole* of the margin against a write that
was committed before the walk and visible on the replica after it - where
the cursor at the newest row seen used to sit however far before the poll
that row happened to be, minutes or hours, and the minute rode on top. What
a wider window costs is rows read twice: nothing for a repo poll, and one
subject fetch per thread inside it for the notifications source, which at a
few dozen threads a day is one in ten polls."""
const OVERLAP_REST = Second(5 * 60)
const OVERLAP_SEARCH = Second(15 * 60)

"""What `sync!` hands a source's `fetch` beside the floor: the inbox's rows,
and whether the notifications are being asked wide (`expect!`)."""
const SyncCtx = @NamedTuple{items::Dict{String,Any}, wide::Bool}

"""One place the inbox is polled from; `sources` makes them, and a test makes
its own.

    fetch(since::String, ctx::SyncCtx) -> (rows, started::Union{Nothing,DateTime})
    row(r, first::Bool) -> the inbox row, or nothing

The two are fields typed `Any`, so each call of one is a dynamic call - under
`--trim` too. The signatures above are the types a `Core.TypedCallable` would
be given, once there is one (TRIM.md, "The plan"); until then this is the
contract `sync!` asserts on what comes back.
"""
Base.@kwdef struct Source
    label::String
    fetch::Any
    overlap::Second
    row::Any
end

"""
    sources(cfg, login; verbose) -> Vector{Source}

Every source the inbox is polled from, in the order they are asked. `fetch`
takes a `since` stamp and returns `(rows, started)` - the raw rows and a lower
bound on GitHub's time when the first request began, see `api_get_dated`, or
`nothing`, for which the bound is asked of the clock; `row` takes one raw row
and whether this is the source's first sight (the backfill), and returns the
entry to write or `nothing` to skip it.

Three kinds. A repo named in `[events] repos` is one REST list with `since=`,
exact. An `owner/*` entry is every repo that owner has, asked as one search
per kind rather than as one poll per repo: `vtjnash/*` is two hundred repos,
and two hundred requests a poll is not a thing to do for a handful of
comments - the cost is fidelity, since search truncates at 1000, so a repo
that has to be seen exactly is still listed by name, and both may be listed at
once. And `/notifications`, which is what the other two emulate, and is only
polled when `pat` finds a token for it: it is the one source that reaches a
closed thread outside every polled repo - an @-mention on a years-old issue,
a repository you watch on github.com and never listed here, a thread you
subscribed to by hand. Measured 2026-09-13: of 32 issue-or-pull-request
threads in one week outside the polled repos, 20 were returned by no search
lane at all.

It goes **first**, and a row is merged over what is there rather than written
over it, so the repo poll's richer row for the same url - state, author,
labels, comments - lands on top of the thread's `lane` and `reason`
rather than in place of them; see `sync!`.
"""
function sources(cfg, login; verbose::Bool = true)
    cfge = jdict(cfg, :events)
    explicit, owners, bad = event_sources(jstrs(cfge, :repos))
    verbose && !isempty(bad) &&
        @printf(warning(), "    ignoring %s: only `owner/*` is a pattern\n", join(bad, ", "))
    srcs = Source[]
    pt = pat()
    if pt !== nothing
        # A name of its own, not `p = p[1]`: the closures below capture it, and
        # a captured variable assigned twice is boxed, every read of it untyped.
        p = pt[1]
        # `all=true`, because GitHub's read state is not this program's: a
        # thread read on github.com and then moved again is still news here.
        # `since` there is compared against when the thread last *notified*,
        # not against `updated_at` - a label edit moves the latter and fires
        # nothing - so a thread comes back exactly when there was something to
        # be told, and always with `updated_at` past the ask, which is what
        # the cursor needs. Newest first and capped at 50 a page, both
        # unlike the repo polls: a page is one point, a poll is one page, and
        # the walk past it is only ever taken on a cold start or after a gap.
        # Newest first is the order `api_paged` warns about, and the warning
        # is about a row leaving from ahead of the cursor between two pages,
        # which shifts the rows behind it up one and drops the first row of
        # the next page onto the page already read. Nothing leaves this list:
        # `all=true` keeps a thread read on github.com, and a thread that
        # arrives mid-walk shifts the rows behind it *down*, so a page
        # boundary can only repeat a row, and the ids absorb that. The one
        # row that does move is a thread that re-notifies mid-walk and jumps
        # to the top - and its new `updated_at` is past the cursor this walk
        # sets, so it is the next poll's, by the same rule as everything else.
        #
        # On the source's first sight - the backfill, hundreds of threads -
        # only a thread that names you fetches its subject; a watched
        # repository's traffic stays a thin row, as a poll's own would be,
        # and is filled in when it next moves or is looked at. Steady state
        # fetches every subject: a few dozen a day.
        push!(srcs, Source(label = "notifications",
                     fetch = (since, ctx) -> begin
            st = Ref{Any}(nothing)
            # **Wide**, while a notification is known to be late - `sync!`
            # asks a day behind the cursor rather than five minutes, in case
            # the one that is late arrives stamped with the event's time
            # rather than its own, the case a normal ask would never see -
            # threads the inbox already has with that stamp are dropped
            # here, before their subject would be fetched again.
            wide = ctx.wide
            params = Dict{String,Any}("all" => "true", "since" => since)
            rows = api_paged("/notifications"; auth = p, per_page = 50, started = st,
                             params = params, max_pages = 60)
            if wide
                known(t) = (s = thread_subject(t); s !== nothing &&
                    String(nz(get(get(ctx.items, s.url, Dict{String,Any}()), "notified", nothing), "")) >= String(t["updated_at"]))
                rows = [t for t in rows if !known(t)]
            end
            # Sixty pages is three thousand threads, which a backfill on a
            # busy account can exceed - and newest first, a walk cut there
            # would lose the *oldest* of the window, with no floor to resume
            # from. So past sixty pages the walk goes on by `before=`, the
            # oldest stamp seen plus a second so a tie is not stepped past,
            # the repeats dropped by id: a boundary that is a stamp, which an
            # arrival cannot shift.
            if length(rows) >= 60 * 50
                seen = Set(String(r["id"]) for r in rows)
                oldest = minimum(String(r["updated_at"]) for r in rows)
                strict = false
                for _ in 1:400
                    b = strict ? oldest : stamp(ts(oldest) + Second(1))
                    more, _ = api_get_dated("/notifications"; auth = p,
                        params = merge(params, Dict{String,Any}("per_page" => 50, "before" => b)))
                    new = [r for r in more if !(String(r["id"]) in seen)]
                    for r in new
                        push!(seen, String(r["id"]))
                        push!(rows, r)
                    end
                    length(more) < 50 && break
                    o = minimum(String(r["updated_at"]) for r in more)
                    strict = o >= oldest && isempty(new)    # a page inside one second
                    oldest = min(oldest, o)
                end
            end
            (rows, st[])
        end,
                     overlap = OVERLAP_REST,
                     row = (t, first) -> thread_row(t, login;
                         fetch = first && !involved_reason(get(t, "reason", nothing)) ?
                                 nothing : path -> api_get(path; auth = p))))
    elseif verbose
        @printf(warning(), "    %-24s skipped: the token is a GitHub App's, and there is no %s\n",
                "notifications", patfile())
    end
    for repo in explicit
        push!(srcs, Source(label = repo,
                     fetch = (since, ctx) -> begin
            st = Ref{Any}(nothing)
            rows = walk_updated(since; started = st) do floor_, n
                api_get_dated("/repos/$repo/issues"; params = Dict{String,Any}(
                    "since" => floor_, "state" => "all", "sort" => "updated",
                    "direction" => "asc", "per_page" => 100, "page" => n))
            end
            # A closed thing that stirred without a comment is not news;
            # the glob below is a search and cannot ask, and the
            # notifications never see one.
            (quiet_closed(repo, rows, since, ctx.items, () -> commented_since(repo, since)), st[])
        end,
                     overlap = OVERLAP_REST,
                     row = (r, _) -> issue_row(r, login)))
    end
    # Looked up inside the closure, so the listing a filter needs is paid only
    # by a source that actually polls.
    keep = keep_forks(cfge)
    for owner in owners, kind in ("is:issue", "is:pull-request")
        push!(srcs, Source(label = string(owner, "/* ", kind),
                     fetch = (since, _) -> begin
            st, cut = Ref{Any}(nothing), Ref(false)
            its, total = search_issues("user:$owner $kind", since; started = st, cut = cut)
            # Ten pages a poll. A walk cut short answers with its floor, so
            # the rest is the next poll's rather than lost - which is what
            # "truncated at 1000" used to mean, before the walk went by stamp.
            cut[] && @printf(report(), "    %-24s cut at %d of %d; the rest next poll\n",
                             string(owner, "/*"), length(its), total)
            keep && return (its, st[])
            kept = drop_forks(its, owner_forks(owner))
            length(kept) == length(its) ||
                @printf(report(), "    %-24s %d on forks skipped\n",
                        string(owner, "/*"), length(its) - length(kept))
            (kept, st[])
        end,
                     overlap = OVERLAP_SEARCH,
                     row = (r, _) -> issue_row(r, login)))
    end
    srcs
end

"""
    sync!(srcs, at; ttl, backfill, now) -> (items, new)

Poll each source that is due and fold what it returned into the inbox; the
unread items, and how many rows arrived. `now` is asked only for a source
seen for the first time, whose backfill has to start somewhere.

**The cursor is GitHub's time just before the source's first request** -
`started`, off that request's own `Date` header less its length, see
`api_get_dated` - and not the newest row the source returned, which it was
until 2026-09-14. It is compared on the server against `updated_at`, so it
has to be GitHub's time and not this machine's: a local clock running ahead
would have the next poll skip whatever landed in the gap, and Windows clocks
have been minutes out. The start of the walk is the one instant that is safe
**whatever order the pages come in**: `since=` makes each page the whole
window as of that request, not the walk as a whole, so an item updated after
its page was read is either read again later - only if the walk is ascending
by `updated`, which moves it to the end - or not read again at all, and the
newest row seen can then be past it. Everything updated after the walk began
is, by definition, either unseen or seen with a stale stamp, and a cursor at
that instant asks for all of it next time. What that costs is the walk's own
late rows read twice, which are free: the inbox is keyed by url. Never
backwards, so a source whose cursor is already past this poll keeps it. A
source that answers without a bound - a test's, or a response with no `Date`
- gets the clock's now, asked then.

**And the ask is from behind the cursor**, by an overlap, because GitHub
promises nothing about a response being a snapshot as of its newest row.
Search is eventually consistent by its own account - an item updated at T can
be missing from `updated:>` for minutes and then appear - and a REST list
comes off a replica, which can be a beat behind, with `updated_at` set by
whichever server took the write. So a cursor at the start of the poll would
step past a change that was made before it and indexed after. Asking from
`cursor - overlap` catches that, and what it costs is rows fetched twice,
which are free: the inbox is keyed by url, and a row already read is dropped
again on arrival. Fifteen minutes for search, five for REST - the second
widened from one when the cursor became the walk's start, since the overlap
is then the whole of the margin - and both past any lag either has shown,
which is an observation and not a promise: GitHub documents no bound.

The one instant that is not an event is the first sight of a source - inbox
zero, so switching this on is not a month of history to dismiss - and that is
GitHub's now off a `Date` header. `polled` is the other clock: when *this
machine* last asked, against the ttl, local and compared only with itself.

A row is **merged** over the entry already at its url, not written in its
place. Two sources can see one url - the notifications source and the poll of
the repo it is in - and each knows something the other does not: the thread
its `reason`, the poll the state and the author. Merging keeps both whichever
came second; overwriting kept whichever came last.

A thread that is not an issue or pull request is a **notice**: a block in
`local.toml` (`notice_row`), unread while it stands and gone once dismissed,
since once the cursor is past a thread nothing can ask for it again and this
file must stay safe to lose. The overlap asks again for what the last poll
read, where a notice dismissed since and one arriving late look the same; so
the inbox keeps `noticed`, what this poll has made into notices, and a thread
at or under its entry is not one again. One that notifies again is past it,
and is back. This is the one writer of `noticed`, and the browser only ever
removes a block where this only ever adds or updates one, so between them
they cannot bring a dismissed notice back; a lost `fetched.json` costs one
overlap's worth of dismissed notices shown again.

`now` and `actors` are the two things here that reach GitHub outside the
sources' own fetches - the server's clock, and who did a notifying thing
on a row awaited past the grace - and both are arguments so a test says what
they answer, the way it says when now is.
"""
function sync!(srcs::Vector{Source}, at::DateTime; ttl = Millisecond(120_000), backfill = Day(0),
               now = server_now, watched = watched_repos, login = Worklog.login(),
               actors = notifying_actors)
    inbox = load_inbox()
    polled, items = inbox["polled"]::Dict{String,String}, inbox["items"]::Dict{String,Any}
    # The cursors are `local.toml`'s - `source_cursors`, how far each source
    # has been read, which is a fact about what was done and not one GitHub
    # can answer - with the inbox's own copy under them for a file from
    # before they moved there. What this poll advances is written back in
    # one go at the end.
    cursors = merge!(copy(inbox["cursors"]::Dict{String,String}), Worklog.source_cursors())
    advanced = Dict{String,String}()
    got = 0
    server = nothing
    failed = get!(inbox, "failed", Dict{String,String}())::Dict{String,String}
    # The threads this poll has made into notices, `id => updated_at`: the
    # overlap asks again for what the last poll read, and a notice dismissed
    # since and one arriving late look the same without it.
    noticed = inbox["noticed"]::Dict{String,String}
    watching = nothing                   # asked once, only if a poll runs
    # The poll can witness for the notifications only where the source runs:
    # on a machine whose token cannot read them there is nothing to expect,
    # and an expectation left from elsewhere is dropped rather than declared
    # late here.
    witness = any(s.label == "notifications" for s in srcs)
    witness || (delete!(inbox, "expect"); delete!(inbox, "wide"))
    due(label) = (last = get(polled, label, nothing);
                  t = last === nothing ? nothing : ts(last);
                  t === nothing || at - t >= ttl)
    # Every due source is asked at once, and folded in the order it was named,
    # as a thread's requests are (`activity`). The sources were asked one
    # after another until 2026-10-22, and a launch after a few hours away
    # waited fifteen seconds on seven of them, two or three apiece, with
    # the frame not yet drawn and nothing said: the comment lists behind
    # `quiet_closed` and a search each take GitHub seconds to answer,
    # whatever they return. Asked together, the poll is its slowest source.
    # What a fetch reads of the inbox (`ctx.items`) it now reads as it stood
    # before the poll, not after the sources ahead of it were folded; the
    # one reader, `quiet_closed`, uses it to carry a quiet row at the stamp
    # the inbox had, and a stamp from before an earlier source's fold is
    # older, which the merge below then writes nothing over. The report is
    # task-local and a task does not inherit it, so each is handed the one
    # this task holds, as `prefetch` does.
    pending = Tuple{Source,Bool,String,String,Task}[]
    rep = Worklog.current_report()
    for src in srcs
        label, overlap = src.label, src.overlap
        due(label) || continue
        first = !haskey(cursors, label)
        if first
            server === nothing && (server = now())
            cursors[label] = stamp(server - backfill)
            # The one source that is not a repository names itself here,
            # where its cursor starts: a thread with no stamp is done up to
            # this day by construction, and the backfill, if any, is unread.
            # The repositories are named when their lists are imported.
            label == "notifications" && Worklog.name_source!(label, cursors[label])
        end
        watching === nothing && (watching = watched())
        cur = cursors[label]
        wide = label == "notifications" && haskey(inbox, "wide")
        s_ = stamp(something(ts(cur)) - (wide ? WIDE : overlap))   # a stamp, set above
        ctx = SyncCtx((items, wide))
        fetch_ = src.fetch
        t = @async task_local_storage(() -> fetch_(s_, ctx), :report, rep)
        push!(pending, (src, first, cur, s_, t))
    end
    for (src, first, cur, s_, t) in pending
        label = src.label
        answer = try
            waited(t)
        catch e
            e isa ApiError || rethrow()
            @printf(warning(), "    %-24s FAILED: %s\n", label, e.msg)
            # Written down - when, then why - so a reader of the file can tell
            # a source that is answering from one that has a token and
            # nothing else, and so the browser's footer can say it
            # (`failing`): the poll before its first frame reports to nobody,
            # and this is the one line of it the reader has to act on.
            # Cleared by the next answer.
            failed[label] = string(stamp(at), " ", e.msg)
            continue
        end
        delete!(failed, label)
        rows = anylist(answer[1])
        started = answer[2]::Union{Nothing,DateTime}
        started === nothing && (started = now())
        skipped = 0
        notices = Pair{String,Vector{Pair{String,Any}}}[]
        # A row is made before any is folded, four at a time: a repository's
        # is made from the list alone, but a notification's asks GitHub for
        # its subject, one request a thread, and a few dozen of those in a
        # line were seconds of a launch. The order is the list's still.
        rowf = src.row
        made = asyncmap(r -> task_local_storage(() -> rowf(r, first), :report, rep),
                        rows; ntasks = 4)
        for (r, row) in zip(rows, made)
            if row === nothing
                n = label == "notifications" ? notice_row(r) : nothing
                if n === nothing
                    skipped += 1
                elseif jstr(noticed, Symbol(n.id), "") < n.at
                    # A thread at or under what this poll already made of it
                    # is a re-read inside the overlap - dismissed or standing,
                    # not a notice again; one past it notified again.
                    noticed[n.id] = n.at
                    push!(notices, n.key => n.fields)
                end
                continue
            end
            url = jstr(row, :url, "")
            old = get(items, url, nothing)
            witness && label != "notifications" &&
                expect!(inbox, url, old, row, at, watching, login; since = s_)
            # A `mentioned` already on the row is kept: the incoming one has
            # none, so the merge leaves it, and a reason that says so now sets it.
            items[url] = latch_mention!(old === nothing ? row : merge!(old, row))
            got += 1
        end
        skipped == 0 || @printf(report(), "    %-24s %d not an issue or pull request, skipped\n",
                                label, skipped)
        # One write for all of them, as a mark is. Only ever an add or an
        # update: the browser and `wl done` only ever remove one.
        if !isempty(notices)
            Worklog.set_blocks!(notices)
            @printf(report(), "    %-24s %d notice%s\n", label, length(notices),
                    length(notices) == 1 ? "" : "s")
        end
        cursors[label] = advanced[label] = max(String(cur), stamp(started))
        polled[label] = stamp(at)
        # What no ask can return again - under the widest ask behind the
        # cursor, a day - has nothing left to be told apart from.
        if label == "notifications"
            floor_ = stamp(something(ts(cursors[label])) - Day(1))  # a stamp, set above
            filter!(kv -> kv[2] >= floor_, noticed)
        end
    end

    witness && settle_expectations!(inbox, items, at, login; actors)
    # Nothing leaves here. A row is dropped by the refresh once the corpus
    # has asked about it and it is read - see `refresh` - and not on
    # `updated <= read`, which it was until 2026-09-16: the marks stamp the
    # last movement at the row's tracking level, and a push, a label or your
    # own comment moves `updated` past that, so a row could stay in here
    # with nothing anybody could write to let it go.
    inbox["cursors"] = cursors           # the copy, for a reader of the file
    save_inbox(inbox)
    Worklog.set_source_cursors!(advanced)
    (items, got)
end

"""A source whose last poll failed: since when, and what it said."""
const Failing = @NamedTuple{label::String, since::String, why::String}

"""
    failing() -> [(label, since, why)]

The sources whose last poll failed, off the inbox's `failed` table, by label:
when it was last tried and what GitHub said. A source that answers is not
here; a source that is skipped for want of a token was never asked and is
not here either. `why` is `""` for an entry from before the reason was kept.
"""
function failing()
    out = Failing[]
    for (label, v) in load_inbox()["failed"]::Dict{String,String}
        parts = split(v, ' '; limit = 2)
        push!(out, (label = label, since = String(parts[1]),
                    why = length(parts) > 1 ? String(strip(parts[2])) : ""))
    end
    sort!(out; by = x -> x.label)
end

# --- the poll as a witness for the notifications ----------------------------
#
# GitHub's notifications have been seen to lag by an hour and, rarely, twelve.
# Whether a late one is stamped with its delivery time or the event's is not
# known, and it matters: stamped at delivery it is past the cursor and the
# next poll returns it; stamped at the event it is behind `cursor - overlap`
# and nothing here would ever ask for it. Nothing about a normal poll can
# tell, since the dangerous case leaves no trace - but for a repository that
# is both polled and watched on github.com, every notifying event has two
# witnesses, and the poll's is not late. So: a polled row that moved in a
# way that notifies - a comment by somebody else, a state change, a new item
# by somebody else - in a watched repository is **expected** to have a thread
# behind it within `EXPECT_GRACE`. One that has not is the lag, observed:
# said on stderr, and the notifications source goes **wide** - a day behind
# its cursor every poll - until the expected thread arrives or `wl refresh
# --caught-up` says to stop waiting. And when it arrives, its stamp against
# the event says which way GitHub stamps a late one, the first time it
# happens.
#
# What does not count: a label or a push, which move `updated_at` and notify
# nobody and which the issues list cannot tell from a comment - so the
# evidence is the comment count rising, the state changing, or the item being
# new: created inside the window this poll asked for, and not merely new to
# the inbox, which drops a row once it is read, so that a label swept over
# seventeen merged pull requests on 2026-09-24 read as seventeen new items
# and held the ask wide - and your own comment, close or review, which
# notify nobody either and which the list cannot tell from anybody else's.
# So an expectation unmet after the grace is checked once against the
# item's timeline (`notifying_actors`): with nobody but you having
# commented, reviewed, closed, merged or reopened it since the row the poll
# replaced, there was nothing to notify of, and it is let go.
#
# Both sides of the comparison have to be the poll's. An import writes its
# inbox row by hand (`inbox_row`), with no comment count it could know and,
# until 2026-12-05, `0` for one and `merged` for a merged pull request where
# the issues list says `closed` - so the first poll to see an imported row
# again, for a label, read a comment arriving or the state changing. Fifteen
# of the 2026-09-17 import were awaited that way, and held the ask wide for
# ten weeks. A count or a state the old row does not have - an import's, or
# a watched thread's thin row - is no evidence, and a state is compared as
# the list says it (`poll_state`).
#
# And an expectation ends. What the wide ask covers is the lag - a thread
# still in flight that will land stamped behind the cursor - and the lag
# has been seen at an hour and, once, twelve; so it reaches a day behind
# the cursor, and an event more than a day old whose thread has not come
# is not late but never coming. Dropped, and said to have never arrived,
# rather than holding the ask wide for nothing. A slow refresh loses
# nothing by it: the normal ask runs from the cursor however far back that
# is, so Monday's poll after a weekend away asks from Friday, and a thread
# for Saturday's comment is in it - delivered by Saturday night - or is
# not coming. Two of the eighteen
# were such: julia#61888, a comment on a thread you had unsubscribed from,
# which GitHub was right not to tell you of; and julia#63442, transferred to
# another repository eighteen minutes after it was opened, whose thread - if
# there was one - names the issue where it went.

"How long a notification may trail the poll's witness before it is late."
const EXPECT_GRACE = Minute(15)

"""How far behind its cursor the notifications are asked while one is late:
the longest a notification has been seen to lag, twelve hours, and margin.
An event older than this whose thread has not come is not coming."""
const WIDE = Day(1)

"""A state as the issues list says it, lowercase, where a merged pull request
is `closed`: what a row the poll did not write is compared as, against one
it did. `""` for none."""
poll_state(s) = (t = lowercase(something(s, "")); t == "merged" ? "closed" : t)

"""Record that `url` moved in a way that should notify, unless a thread with a
stamp at or past the movement is already here. `old` is the inbox row the
poll's `row` replaces, or `nothing`; `since` is where this poll's ask began,
which a new item was created after."""
function expect!(inbox, url, old, row, at::DateTime, watched::Set{String}, login::AbstractString;
                 since::AbstractString = "")
    jstr(row, :repo, "") in watched || return
    ev = jstr(row, :updated, "")
    isempty(ev) && return
    created = jstr(row, :created, "")
    # What the old row does not say is no evidence: see the head of this
    # section for the import that said `0` and `merged`.
    evidence = old === nothing ? get(row, "author", nothing) != login &&
                                 !isempty(created) && created >= since :
               ((haskey(old, "comments") &&
                 jint(row, :comments, 0) > jint(old, :comments, 0)) ||
                (haskey(old, "state") &&
                 poll_state(jstr(row, :state)) != poll_state(jstr(old, :state))))
    evidence || return
    notified = old === nothing ? "" : jstr(old, :notified, "")
    notified >= ev && return
    exp = get!(inbox, "expect", Dict{String,Any}())
    haskey(exp, url) && String(exp[url]["event"]) >= ev && return
    # `after`, where whatever moved it lies past: the stamp of the row the
    # poll replaced, and `""` for an item new to the inbox, whose opening is
    # the movement and no timeline event.
    exp[url] = Dict{String,Any}("event" => ev, "seen" => stamp(at),
                                "after" => old === nothing ? "" : jstr(old, :updated, ""))
    nothing
end

"""Go over what is expected: satisfied by a thread that arrived, dropped when
nobody but you turns out to have moved it, and otherwise - past the grace - the
lag, said, with the wide ask switched on until it is met - or until the
event is further back than the wide ask reaches (`WIDE`), when it is dropped
as never arrived. `actors` is [`notifying_actors`](@ref), or what stands in
for it."""
function settle_expectations!(inbox, items, at::DateTime, login::AbstractString;
                              actors = notifying_actors)
    exp = get(inbox, "expect", nothing)
    (exp === nothing || isempty(exp)) && (haskey(inbox, "wide") || return; )
    exp === nothing && (exp = Dict{String,Any}())
    late = 0
    never = String[]
    for (url, e) in collect(exp)
        ev, seen = String(e["event"]), ts(String(e["seen"]))
        row = get(items, url, nothing)
        # Gone from the inbox: the refresh dropped it, having asked about it
        # and found it read, and nothing is left for a thread to arrive on.
        row === nothing && (delete!(exp, url); continue)
        notified = row === nothing ? "" : jstr(row, :notified, "")
        if notified >= ev
            # Arrived. How long after the event, and stamped with which time:
            # a stamp within a minute of the event is the event's own, and
            # the answer to the question at the head of this section.
            n, v = ts(notified), ts(ev)
            if n !== nothing && v !== nothing && haskey(inbox, "wide")
                lag = Dates.value(at - v) ÷ 60_000
                own = Dates.value(n - v) ÷ 60_000
                @printf(report(), "    %-24s %s: the notification arrived %d min after the event, stamped %s\n",
                        "notifications", url, lag,
                        own < 1 ? "with the EVENT's time - a late one is behind the cursor" :
                                  "at delivery ($own min after)")
            end
            delete!(exp, url)
            continue
        end
        seen === nothing && (delete!(exp, url); continue)
        # Past what the wide ask reaches: no ask will return it now.
        v = ts(ev)
        if v === nothing || at - v > WIDE
            delete!(exp, url)
            push!(never, url)
            continue
        end
        at - seen < EXPECT_GRACE && continue
        # Unmet past the grace. Your own comment, close or review notifies
        # nobody and the list could not tell; one look at the timeline since
        # the row it replaced settles it. An item new to the inbox has no
        # event there for its opening, and an author the poll already said
        # was not you.
        if !get(e, "checked", false)
            e["checked"] = true
            after = jstr(e, :after, ev)
            who = isempty(after) ? nothing : actors(url, after)
            if who !== nothing && all(==(login), who)
                delete!(exp, url)
                continue
            end
        end
        late += 1
    end
    isempty(never) ||
        @printf(warning(), "    %-24s %d awaited notification(s) never arrived, and are older than the wide ask reaches; let go: %s\n",
                "notifications", length(never), join(sort!(never), " "))
    if late > 0
        if !haskey(inbox, "wide")
            inbox["wide"] = stamp(at)
            @printf(warning(), "    %-24s LAGGING: %d polled row(s) moved with no notification after %d min; asking a day behind the cursor until it arrives, or `wl refresh --caught-up`\n",
                    "notifications", late, Dates.value(EXPECT_GRACE))
        else
            @printf(warning(), "    %-24s still lagging: %d awaited, wide since %s\n",
                    "notifications", late, inbox["wide"])
        end
    elseif haskey(inbox, "wide") && isempty(exp)
        delete!(inbox, "wide")
        @printf(report(), "    %-24s %s; the ask is narrow again\n", "notifications",
                isempty(never) ? "caught up: every awaited notification arrived" :
                                 "nothing left awaited")
    end
    isempty(exp) ? delete!(inbox, "expect") : (inbox["expect"] = exp)
    nothing
end

"""The timeline events that notify a watcher: a comment, a review, and the
three changes of state."""
const NOTIFYING = ("commented", "reviewed", "closed", "merged", "reopened")

"""
    notifying_actors(url, after) -> logins, or nothing

Who commented on, reviewed, closed, merged or reopened `url` after `after`,
off its timeline: on demand, once for an expectation unmet past the grace.
The whole timeline, a page of a hundred at a time, since it is oldest first
and takes no `since`; a review is dated by `submitted_at` and named by its
`user`, the rest by `created_at` and `actor`. `nothing` when it cannot be
read whole: unknown is not yours. It replaced the author of the last
comment (2026-12-05), which could not see your own close or review and so
called each one a lag.
"""
function notifying_actors(url::AbstractString, after::AbstractString)
    parts = split(String(url), '/')
    length(parts) >= 7 || return nothing
    out = String[]
    try
        for n in 1:30
            evs = api_get("/repos/$(parts[4])/$(parts[5])/issues/$(parts[7])/timeline";
                          params = Dict{String,Any}("per_page" => 100, "page" => n))
            for e in evs
                kind = jstr(e, :event, "")
                kind in NOTIFYING || continue
                when = kind == "reviewed" ? jstr(e, :submitted_at, "") : jstr(e, :created_at, "")
                when > after || continue
                who = jstr(jobj(e, kind == "reviewed" ? :user : :actor), :login, "")
                push!(out, who)
            end
            length(evs) < 100 && return out
        end
        nothing                                  # cut short: not read whole
    catch e
        e isa ApiError || rethrow()
        nothing
    end
end

"""Stop waiting: `wl refresh --caught-up`. Every expectation dropped and the
ask narrow again, on the user's word that the notifications are fine."""
function caught_up!()
    inbox = load_inbox()
    n = length(get(inbox, "expect", Dict()))
    delete!(inbox, "expect"); delete!(inbox, "wide")
    save_inbox(inbox)
    n
end

"""Poll the clocks, and answer with everything the inbox holds.

An **incremental** sync, not a window. Each source keeps a cursor, and a poll
asks only for what has changed since it - so a repo seeing dozens of events a
day costs a handful of rows per poll rather than a re-read of the last month,
and nothing ages out unread because the window moved past it.

A source seen for the first time starts at *now*, so turning this on is inbox
zero rather than a month of history to dismiss. `backfill_days` moves that start
back if some is wanted.

**The inbox is a clock, never an answer.** What it holds is every url a
source has said moved, with GitHub's time for the newest thing it saw, until
the refresh has asked about the url and the row is read; whether a row is
*unread* is `seen_of`'s to say, over the corpus and these rows alike. This
used to be named for the unread list and prune on the done stamp, which was
one of three answers to the question. The sources are `sources`, the loop is
`sync!`.
"""
function poll(cfg, login, at::DateTime; verbose::Bool = true)
    cfge = jdict(cfg, :events)
    srcs = sources(cfg, login; verbose = verbose)
    isempty(srcs) && return OrderedDict{String,Any}[]
    token()         # Fail once, loudly. Without a token every repo fails the
                    # same way and the result degrades into a silently empty
                    # unread list rather than an error.
    items, got = sync!(srcs, at; login = login,
        ttl = Millisecond(round(Int, 1000 * jfloat(cfge, :activity_ttl_seconds, 120.0))),
        backfill = Day(jint(cfge, :backfill_days, 0)))
    out = collect(OrderedDict{String,Any}, values(items))
    sort!(out; by = e -> e["updated"], rev = true)
    verbose && @printf(report(), "  %-16s %4d in the inbox (%d new across %d source(s))\n",
                       "activity", length(out), got, length(srcs))
    out
end

"""Put items into the inbox as unread, without a poll having found them.

The activity lane only watches the repos in `config.toml`, and an imported item
is imported *because* its repo is not one of them - so no poll will ever put it
in front of you. This is the hand-delivery: the same entry a poll would have
written, and the done stamp cleared, so it arrives in the unread lane and leaves
it the same way everything else does.

Deliberately not a cursor: nothing is advanced and nothing is claimed to have
been seen. One entry per row, and the row is whatever the caller could learn
about the item.

`overwrite = false` leaves an entry a *poll* already wrote. Much of what gets
imported is an old issue in a repo that is tracked anyway, or a pull request of
yours in one that is not - so the url is often already in here, with a comment
count and a state this caller does not have. Marking it unread is the whole of
what is wanted in that case; replacing it with a thinner row is not.
"""
function inbox_add!(rows; overwrite::Bool = true)
    inbox = load_inbox()
    items = inbox["items"]::Dict{String,Any}
    urls = String[]
    for r in rows
        u = jstr(r, :url, "")
        (overwrite || !haskey(items, u)) && (items[u] = r)
        u in urls || push!(urls, u)
    end
    save_inbox(inbox)
    mark_unread(urls)          # a done stamp from last time would hide it again
    length(urls)
end

"Is this url in the inbox already? What tells an import's own row from a poll's."
in_inbox(url::AbstractString) = haskey(load_inbox()["items"], String(url))

"""Take entries back out of the inbox. The other half of `inbox_add!`.

An import that is undone has to undo both halves of the hand-delivery, and the
row is the half that outlives the session: `imported` goes back out of
`local.toml` and the done stamp is put back, but an entry left in `fetched.json`
keeps the item in the unread lane for as long as it stays there - there is no
poll that would ever clear it, because the reason the item was imported is that
no poll covers its repo.

Only rows this program put there should be handed to it. A poll's own entry is
a record of something that actually happened and is not an import's to remove.
"""
function inbox_drop!(urls)
    inbox = load_inbox()
    items = inbox["items"]
    n = 0
    for u in urls
        haskey(items, String(u)) && (delete!(items, String(u)); n += 1)
    end
    n == 0 || save_inbox(inbox)
    n
end

"""What a task answered, or what it threw - and not the `TaskFailedException`
`fetch` wraps it in, so a caller reading the error reads the request's."""
function waited(t::Task)
    try
        fetch(t)
    catch e
        e isa TaskFailedException ? throw(e.task.exception) : rethrow()
    end
end

"""Fetch a thread live - the part email used to hand you.

Returns `(body, comments, commits, events, lines)`. The commits and the state
events are what the thread is read *with*: "they replied, then pushed, then
replied, then it was merged" is one sequence, and having the pushes arrive on
a second cadence from a second cache is how it came to be read as two. Callers
that only want the conversation destructure the first two and are none the
wiser. `lines` is how big the whole change is, [`activity`](@ref)'s third.

A review comment in a thread somebody has resolved carries `resolved`, put on
it here from the GraphQL half, REST having no trace of it. Only a review
comment: an issue comment's id is from another sequence, and may be the same
number.

Every request is started before any is waited on - the GraphQL half, the
issue, its comments and its review comments - so what a person waits for is
the slowest of them rather than the sum. The GraphQL half is
also the only part allowed to come back empty on failure: a pull request whose
commits could not be read is a line missing from a list rather than a reason
to show no thread at all.

The thread is the last `limit` comments, and a review is cut where they are
([`thread_window`](@ref)).
"""
function thread(url::AbstractString; limit::Int = 10)
    parts = split(url, '/')
    owner_repo = join(parts[4:5], '/')
    num = parts[end]
    none = (OrderedDict{String,Any}[], OrderedDict{String,Any}[], OrderedDict{String,Any}(), Int[])
    act = @async try; activity(url); catch; none; end
    # Not a PR, or no review comments: an `ApiError` is none.
    rcs = @async try
        api_paged("/repos/$owner_repo/pulls/$num/comments"; confirm = false)
    catch e
        e isa ApiError || rethrow()
        Any[]
    end
    ics = @async api_paged("/repos/$owner_repo/issues/$num/comments"; confirm = false)
    body = api_get("/repos/$owner_repo/issues/$num")[1]
    cs = waited(ics)
    rs = waited(rcs)
    append!(cs, rs)
    sort!(cs; by = c -> c["created_at"])
    commits, events, lines, settled = try; fetch(act); catch; none; end
    mark_resolved!(rs, settled)
    cs, events = thread_window(cs, events, limit)
    (body, cs, commits, events, lines)
end

"Put `resolved` on each review comment whose id is in `ids`."
function mark_resolved!(rs, ids)
    for c in rs
        jint(c, :id, 0) in ids && (c["resolved"] = true)
    end
    rs
end

"""The last `limit` comments, and the events left to read with them: a review
older than the first comment kept is cut with the comments of its age, being
said in the thread as they are. **Only when something was cut.** A thread
shown whole starts at its opening post and not at its first comment, and
measuring from the comment dropped the review that came before anybody
answered - julia#63333, whose changes requested were the reason for the one
comment under them and were not there. The state changes are kept wherever
they fall, which is `activity_list`'s to say why."""
function thread_window(cs, events, limit::Int)
    length(cs) > limit || return (cs, events)
    cs = cs[end - limit + 1:end]
    from = isempty(cs) ? "" : jstr(first(cs), :created_at, "")
    (cs, filter(e -> jstr(e, :kind, "") != "review" || jstr(e, :at, "") >= from, events))
end

"""The last commits on a pull request's branch - `oid`, `at`, `headline`, `by`
- and what happened to its state - `kind`, `at`, `by`, and what else the event
says - in one request. Its reviews are among the events, `kind` `review`, with
the verdict as `state`, the `body` and the `url`.

And third, how big the pull request's whole change is, as GitHub counts it:
`additions` and `deletions`, the `+N -M` its page leads with. Here because
this is the one request about a single pull request that the thread already
waits for, and not on the lanes, which would ask it of every row on every
refresh for a number read off one pane. Empty for an issue.

And fourth, the ids of the review comments in a resolved thread
([`resolved_ids`](@ref)), for the same reason: it is this request or another.

The commits are empty for an issue, which has no branch. GraphQL rather than
`/pulls/N/commits`, for one reason that decides it: REST returns commits
oldest-first and pages forward, so the *newest* thirty of a four-hundred-commit
branch are four requests away, while `commits(last: 30)` is one request and
one rate-limit point for exactly the end anybody is reading.

`committedDate` and not `authoredDate`: a rebase rewrites the first and keeps
the second, and the question this answers is when the branch moved rather than
when the work was originally done.

The events are the ones that change what the item *is* - closed, merged,
reopened, converted to draft, ready for review - which the comments never say
and the thread used to end without: a pull request read to its last comment
looked open when it had been merged an hour later. `closed` carries what
closed it when GitHub knows - the pull request, `julia#63266`, or the commit -
and why, when the closer said (`not planned`, `duplicate`); `merged` the branch
it went into and the merge commit. A merge is two events on the timeline,
`MergedEvent` and a `ClosedEvent` the same second, and the second is dropped
here: one thing happened.

Uncached on purpose. It is stored inside the thread's own cache entry, so it
ages with the thread it is drawn into and a hit on one can never be a miss on
the other - which is what the two-threshold window on that entry is for: a
cached thread goes up at once, and a fetch that had to wait on this would have
been exactly the pause it exists to avoid.
"""
function activity(url::AbstractString; n::Int = 30)
    closed = "... on ClosedEvent { createdAt actor { login } stateReason closer { __typename" *
             " ... on PullRequest { number repository { nameWithOwner } url }" *
             " ... on Commit { abbreviatedOid url } } }\n"
    d = gh_graphql(
        "query(\$u: URI!, \$n: Int!) { resource(url: \$u) {\n" *
        "  ... on PullRequest {\n" *
        "    additions deletions\n" *
        "    commits(last: \$n) { nodes { commit {\n" *
        "      oid committedDate messageHeadline\n" *
        "      author { user { login } name }\n" *
        "    } } }\n" *
        "    timelineItems(last: 30, itemTypes: [CLOSED_EVENT, MERGED_EVENT, REOPENED_EVENT," *
        " CONVERT_TO_DRAFT_EVENT, READY_FOR_REVIEW_EVENT]) { nodes { __typename\n" *
        "      " * closed *
        "      ... on MergedEvent { createdAt actor { login } mergeRefName commit { abbreviatedOid } }\n" *
        "      ... on ReopenedEvent { createdAt actor { login } }\n" *
        "      ... on ConvertToDraftEvent { createdAt actor { login } }\n" *
        "      ... on ReadyForReviewEvent { createdAt actor { login } }\n" *
        "    } }\n" *
        "    reviews(last: \$n, states: [APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED]) { nodes {\n" *
        "      author { login } state submittedAt body url\n" *
        "    } }\n" *
        "    " * RESOLVED_THREADS * "\n" *
        "  }\n" *
        "  ... on Issue {\n" *
        "    timelineItems(last: 30, itemTypes: [CLOSED_EVENT, REOPENED_EVENT]) { nodes { __typename\n" *
        "      " * closed *
        "      ... on ReopenedEvent { createdAt actor { login } }\n" *
        "    } }\n" *
        "  }\n" *
        "} }";
        vars = Dict{String,Any}("u" => String(url), "n" => n))
    (activity_of(d, url)..., resolved_ids(d))
end

"""The tips a pull request's base has had and may not have now, as shas, for
`p` to know which commits of an old head were the base's: `former` for
`branch_moved`. Throws when GitHub does not answer.

**GitHub wrote them down**, so nothing is stored at the mark and any head there
ever was can be asked about. In two places, and neither is enough. On the pull
request's own timeline, a base that was force-pushed is a
`BaseRefForcePushedEvent` with the commit before it - sometimes: julia#63464
and #62939 have force-pushes of their base that it does not say. And a base
other than a project's main branch is mostly a pull request itself, whose own
timeline has every head it was force-pushed from, and whose last head outlives
its branch.

A base that was *changed* - a stack's, when the pull request under this one
merged and its branch went - is only a name, in one of two events, and what the
name held is asked after the same way, with the branch if it is still there.
Every pull request opened from a name, since a backports branch is used for one
after another.

Of julia's 3104 rows here on 2026-12-18, 105 had a base force-pushed and as many
again one changed. One request, and another when there is a name. Cached as the
thread is, since `p` on one row is pressed more than once.
"""
function former_bases(url::AbstractString, repo::AbstractString, base::AbstractString)
    key = bases_key(url, base)
    hit = cache_get(key, Worklog.CACHE_FRESH[])
    hit === nothing || return String[String(x) for x in hit[1]]
    owner, name = split(repo, '/')
    vars = Dict{String,Any}("o" => String(owner), "r" => String(name))
    ask(i, n) = (vars["n$i"] = n; vars["q$i"] = string("refs/heads/", n);
                 "  b$i: ref(qualifiedName: \$q$i) { target { oid } }\n" *
                 "  p$i: pullRequests(headRefName: \$n$i, last: 20) { nodes { headRefOid isCrossRepository\n" *
                 "    timelineItems(last: 50, itemTypes: [HEAD_REF_FORCE_PUSHED_EVENT]) { nodes {\n" *
                 "      ... on HeadRefForcePushedEvent { beforeCommit { oid } } } } } }\n")
    vars["u"] = String(url)
    d = gh_graphql(
        "query(\$u: URI!, \$o: String!, \$r: String!, \$n1: String!, \$q1: String!) {\n" *
        "  resource(url: \$u) { ... on PullRequest {\n" *
        "  timelineItems(last: 100, itemTypes: [BASE_REF_FORCE_PUSHED_EVENT, BASE_REF_CHANGED_EVENT," *
        " AUTOMATIC_BASE_CHANGE_SUCCEEDED_EVENT]) { nodes { __typename\n" *
        "    ... on BaseRefForcePushedEvent { beforeCommit { oid } }\n" *
        "    ... on BaseRefChangedEvent { previousRefName }\n" *
        "    ... on AutomaticBaseChangeSucceededEvent { oldBase }\n" *
        "  } } } }\n  repository(owner: \$o, name: \$r) {\n" * ask(1, String(base)) * "} }"; vars = vars)
    shas, names = bases_of(d)
    append!(shas, named_tips(jobj(d, :repository), 1))
    filter!(!=(base), names)
    if !isempty(names)
        delete!(vars, "u")
        asks = join(ask(i, n) for (i, n) in enumerate(names))
        d = gh_graphql(string("query(\$o: String!, \$r: String!",
                              (", \$n$i: String!, \$q$i: String!" for i in eachindex(names))...,
                              ") { repository(owner: \$o, name: \$r) {\n", asks, "} }"); vars = vars)
        append!(shas, named_tips(jobj(d, :repository), length(names)))
    end
    cache_put(key, unique!(shas))
    shas
end

"The cache key of `former_bases`: by the base too, which can be changed."
bases_key(url, base) = string("bases:", url, "@", base)

"The shas in the timeline of `former_bases`'s first answer, and the names."
function bases_of(d)
    shas, names = String[], String[]
    for e in jnodes(jobj(d, :resource), :timelineItems)
        # Null where GitHub has lost the commit; the others are still said.
        push!(shas, jstr(jobj(e, :beforeCommit), :oid, ""))
        push!(names, jstr(e, :previousRefName, ""), jstr(e, :oldBase, ""))
    end
    filter!(!isempty, shas), unique!(filter!(!isempty, names))
end

"Where each of `n` names in an answer is now, and every head of a pull request opened from it."
function named_tips(r, n::Int)
    shas = String[]
    for i in 1:n
        push!(shas, jstr(jobj(jobj(r, Symbol("b", i)), :target), :oid, ""))
        for p in jnodes(r, Symbol("p", i))
            # A fork's branch of the same name was never this one's base.
            jbool(p, :isCrossRepository, false) === true && continue
            push!(shas, jstr(p, :headRefOid, ""))
            for e in jnodes(p, :timelineItems)
                push!(shas, jstr(jobj(e, :beforeCommit), :oid, ""))
            end
        end
    end
    filter!(!isempty, shas)
end

"The answer to [`activity`](@ref)'s query, read into its two lists and the size."
function activity_of(d, url::AbstractString)
    r = jobj(d, :resource)
    commits = OrderedDict{String,Any}[]
    for x in jnodes(r, :commits)
        c = jobj(x, :commit)
        oid = jstr(c, :oid)
        oid === nothing && continue
        # The GitHub login where the committer has an account, the name off the
        # commit where they do not - a co-author or an unlinked email is still
        # somebody, and "?" beside a push reads as a bug rather than as a fact.
        a = jobj(c, :author)
        who = something(jstr(jobj(a, :user), :login), jstr(a, :name), "")
        push!(commits, OrderedDict{String,Any}(
            "oid" => oid, "at" => jstr(c, :committedDate, ""),
            "headline" => jstr(c, :messageHeadline, ""), "by" => who))
    end
    events = OrderedDict{String,Any}[]
    repo = join(split(url, '/')[4:5], '/')
    for e in jnodes(r, :timelineItems)
        kind = get(Dict("ClosedEvent" => "closed", "MergedEvent" => "merged",
                        "ReopenedEvent" => "reopened", "ConvertToDraftEvent" => "draft",
                        "ReadyForReviewEvent" => "ready"),
                   jstr(e, :__typename, ""), "")
        isempty(kind) && continue
        ev = OrderedDict{String,Any}(
            "kind" => kind, "at" => jstr(e, :createdAt, ""),
            "by" => jstr(jobj(e, :actor), :login, ""))
        if kind == "closed"
            why = jstr(e, :stateReason, "")
            why in ("", "COMPLETED") || (ev["reason"] = lowercase(replace(why, "_" => " ")))
            c = jobj(e, :closer)
            if c !== nothing
                # The item's own spelling for a pull request: the repository's
                # name and the number, the owner too when it is another one.
                ev["closer"] = if jstr(c, :__typename, "") == "PullRequest"
                    rn = jstr(jobj(c, :repository), :nameWithOwner, "")
                    string(rn == repo ? last(split(rn, '/')) : rn, "#", jint(c, :number, 0))
                else
                    jstr(c, :abbreviatedOid, "")
                end
                ev["closer_url"] = jstr(c, :url, "")
            end
        elseif kind == "merged"
            ev["into"] = jstr(e, :mergeRefName, "")
            ev["oid"] = jstr(jobj(e, :commit), :abbreviatedOid, "")
        end
        push!(events, ev)
    end
    # The reviews, which are said in the thread as much as a comment is: an
    # approval with no words was the one movement the pane never showed, and
    # the words of one that had them were nowhere at all. A `COMMENTED` review
    # with no body is only the wrapper its line comments arrived in, and those
    # are in the thread already.
    for x in jnodes(r, :reviews)
        state = lowercase(jstr(x, :state, ""))
        body = jstr(x, :body, "")
        at = jstr(x, :submittedAt, "")
        (isempty(at) || state == "commented" && isempty(strip(body))) && continue
        push!(events, OrderedDict{String,Any}(
            "kind" => "review", "at" => at, "by" => jstr(jobj(x, :author), :login, ""),
            "state" => state, "body" => body, "url" => jstr(x, :url, "")))
    end
    # The close that is the merge's other half, not a second thing.
    merged_at = Set(e["at"] for e in events if e["kind"] == "merged")
    filter!(e -> !(e["kind"] == "closed" && e["at"] in merged_at), events)
    sort!(events; by = e -> e["at"])
    lines = OrderedDict{String,Any}()
    adds, dels = jint(r, :additions), jint(r, :deletions)
    if adds !== nothing && dels !== nothing
        lines["additions"] = adds
        lines["deletions"] = dels
    end
    (commits, events, lines)
end

# --- writing ---------------------------------------------------------------
#
# Everything above reads. What follows is every function in the program that
# changes anything on GitHub: a comment, a thread on a pending review,
# submitting or discarding one, a reply, a whole review, and a label.
#
# They return a status string - empty for success, the failure otherwise - so a
# caller can put it in the footer; `add_review_thread` returns the draft's new
# state beside it, because the browser has to hold what it just added to. None
# of them raise: a review that will not post is a message to read, not a stack
# trace over the frame you were reading.
#
# A 403 here is worth naming specially. The sandbox's App token is scoped for
# reading, so every one of these fails that way in this environment, and the
# generic message ("Resource not accessible by integration") reads like a bug in
# the request rather than the one thing it actually means.

"Post one write, turning any failure into a line of text."
function _write(f)
    try
        f()
        ""
    catch e
        msg = first(sprint(showerror, e), 300)
        occursin("not accessible by integration", msg) || occursin("403", msg) ?
            "refused: this token cannot write. It needs a PAT with issues and \
             pull_requests write access - see Infrastructure in TODO.md" :
            first(msg, 160)
    end
end

_repo_num(url) = (join(split(url, '/')[4:5], '/'), split(url, '/')[end])

"Drop the cached reads an item's own write has just invalidated."
function _invalidate(url)
    # `merge:` is here rather than only in `merge_pr`, because the writes that
    # change whether a pull request can be merged are the *other* ones: an
    # approval takes it from `BLOCKED` to `CLEAN`, and `M` pressed straight
    # after `A` should not read the state the approval was submitted against.
    for k in ("thread:", "reviewcomments:", "itemmeta:", "merge:")
        cache_drop(string(k, url))
    end
end

"""Comment on the pull request or issue as a whole."""
function post_comment(url::AbstractString, body::AbstractString)
    r, n = _repo_num(url)
    _write() do
        rest("POST", "/repos/$r/issues/$n/comments"; body = Dict("body" => String(body)))
        _invalidate(url)
    end
end

# --- a review, written a comment at a time ----------------------------------
#
# GitHub's own answer to "five remarks should be one notification" is a *pending
# review*: a draft that lives on GitHub, is visible only to its author, and is
# submitted later as one thing. That is what "Start a review" does in the web UI,
# and it means the batch is durable without this program storing a line of it -
# quitting, or losing the machine, leaves the draft where a browser or the app
# will find it.
#
# Three mutations do all of it, and there is no REST for any of them:
# `addPullRequestReview` with `threads` and no `event` creates the draft,
# `addPullRequestReviewThread` appends to it, `submitPullRequestReview` sends it.

"""The pull request's node id, and the pending review of yours on it if any -
with the commit the draft is pinned to, since every thread added to it is
numbered against that commit and nothing else.

One query for both, because the id is what a mutation needs and the review is
what the browser needs to show. `nothing` when the url is not a pull request.

Cached briefly rather than not at all: this runs when an item is selected, and
moving up and down a list should not be a request a row. Every mutation below
writes the new state straight into that cache, so what is on screen is right at
once rather than after the entry expires.
"""
function review_state(url::AbstractString; ttl = 60.0)
    key = string("review:", url)
    hit = cache_get(key, ttl)
    hit === nothing || return _review_shape(hit[1])
    d = gh_graphql(
        "query(\$u: URI!, \$me: String!) { resource(url: \$u) { ... on PullRequest " *
        "{ id reviews(states: PENDING, first: 1, author: \$me) " *
        "{ nodes { id comments { totalCount } commit { oid } } } } } }";
        vars = Dict{String,Any}("u" => String(url), "me" => Worklog.login()))
    r = jobj(d, :resource)
    id = jstr(r, :id)
    id === nothing && return nothing
    ns = jnodes(r, :reviews)
    p = isempty(ns) ? nothing : first(ns)
    v = OrderedDict{String,Any}("id" => id, "review" => jstr(p, :id, ""),
                                "n" => jint(jobj(p, :comments), :totalCount, 0),
                                "head" => jstr(jobj(p, :commit), :oid, ""))
    cache_put(key, v)
    _review_shape(v)
end

# `head` with a default: an entry written before the field was asked for.
_review_shape(v) = (id = something(jstr(v, :id)), review = something(jstr(v, :review)),
                    n = something(jint(v, :n)), head = jstr(v, :head, ""))

"""What was last known of the draft on this pull request, however long ago -
the entry `review_state` wrote and every mutation since rewrote - or
`nothing` where nothing ever asked. The browser's count of a draft's comments
is read from here: GitHub's own count, from the one query that carries it,
rather than a tally kept in the session, which a draft found on the item
never had (it read `0`) and a comment made on github.com never moved."""
function known_review(url::AbstractString)
    hit = cache_get(string("review:", url), Inf)
    hit === nothing ? nothing : _review_shape(hit[1])
end

"Remember what a mutation just made true, so the next frame does not ask."
function _review_put(url, id, review, n, head)
    cache_put(string("review:", url),
              OrderedDict{String,Any}("id" => String(id), "review" => String(review),
                                      "n" => Int(n), "head" => String(head)))
    (id = String(id), review = String(review), n = Int(n), head = String(head))
end

"""Add one thread to your pending review, starting one if there is none.

Returns `(state, "")` or `(nothing, error)`. `start_line` makes it a range, the
same way it does for a comment posted on its own.

`head` is the commit the line number was read against - the head the diff on
screen was computed at, when that is known. A line number is nothing without
it: GitHub resolves `line` against a commit, and the commit it takes by default
is the pull request's head *at the moment of posting*, which is the head the
diff was read at only until somebody pushes. So a new draft is pinned to `head`
outright, through `commitOID`. A draft already open is pinned to whatever it
started on and the mutation that appends to it has no say, so when that is a
different commit from `head` the thread is refused rather than misplaced: the
draft is sent as it stands, with `A`, and the next comment starts one on the
head now. An empty `head` - a diff gh served, which is at the head now for as
long as gh's copy is fresh - leaves both to GitHub's default, as before.

The two mutations differ only in which id they carry, so which one runs is
decided by whether a draft is already open rather than by the caller. `state`
and `graphql` are parameters so the suite can drive the refusal without a
token.
"""
function add_review_thread(url::AbstractString, path::AbstractString, line::Integer,
                           side::AbstractString, body::AbstractString;
                           start_line = nothing, head::AbstractString = "",
                           state = review_state, graphql = gh_graphql)
    stt = try
        state(url)
    catch e
        return (nothing, first(sprint(showerror, e), 200))
    end
    stt === nothing && return (nothing, "not a pull request")
    if !isempty(stt.review) && !isempty(head) && !isempty(stt.head) && stt.head != head
        return (nothing,
                string("the draft review (", stt.n, ") is on ", first(stt.head, 8),
                       " and the head is now ", first(head, 8),
                       " - A sends the draft as it stands; the next comment starts one on the head now"))
    end
    vars = Dict{String,Any}("path" => String(path), "body" => String(body),
                            "line" => Int(line), "side" => String(side))
    start_line === nothing || Int(start_line) >= Int(line) ||
        (vars["startLine"] = Int(start_line); vars["startSide"] = String(side))
    try
        if isempty(stt.review)
            vars["pr"] = stt.id
            isempty(head) || (vars["commit"] = String(head))
            d = graphql(
                "mutation(\$pr: ID!, \$commit: GitObjectID, \$path: String!, " *
                "\$body: String!, \$line: Int!, " *
                "\$side: DiffSide!, \$startLine: Int, \$startSide: DiffSide) " *
                "{ addPullRequestReview(input: {pullRequestId: \$pr, commitOID: \$commit, " *
                "threads: [{path: \$path, body: \$body, line: \$line, side: \$side, " *
                "startLine: \$startLine, startSide: \$startSide}]}) " *
                "{ pullRequestReview { id } } }"; vars = vars)
            rid = d.addPullRequestReview.pullRequestReview.id
            return (_review_put(url, stt.id, rid, 1, head), "")
        else
            vars["rev"] = stt.review
            graphql(
                "mutation(\$rev: ID!, \$path: String!, \$body: String!, \$line: Int!, " *
                "\$side: DiffSide!, \$startLine: Int, \$startSide: DiffSide) " *
                "{ addPullRequestReviewThread(input: {pullRequestReviewId: \$rev, " *
                "path: \$path, body: \$body, line: \$line, side: \$side, " *
                "startLine: \$startLine, startSide: \$startSide}) " *
                "{ thread { id } } }"; vars = vars)
            # The draft's commit stays what the query said, empty included: a
            # draft nothing here pinned is on a head nobody has named, and
            # guessing `head` for it would refuse the next thread for nothing.
            return (_review_put(url, stt.id, stt.review, stt.n + 1, stt.head), "")
        end
    catch e
        (nothing, first(sprint(showerror, e), 300))
    end
end

"""Send the pending review, with a verdict and an optional covering note.

The note is left out when blank rather than sent as an empty string, so that
a draft whose comments are the whole review goes as one with no body - the
same as `submit_review` below, and as the web UI.
"""
function submit_pending(url::AbstractString, review::AbstractString,
                        event::AbstractString, body::AbstractString)
    _write() do
        gh_graphql(
            "mutation(\$rev: ID!, \$ev: PullRequestReviewEvent!, \$body: String) " *
            "{ submitPullRequestReview(input: {pullRequestReviewId: \$rev, " *
            "event: \$ev, body: \$body}) { pullRequestReview { id } } }";
            vars = Dict{String,Any}("rev" => String(review), "ev" => String(event),
                                    "body" => isempty(strip(body)) ? nothing : String(body)))
        cache_drop(string("review:", url))
        _invalidate(url)
    end
end

"""Throw the pending review away. The comments in it go with it."""
function discard_pending(url::AbstractString, review::AbstractString)
    _write() do
        gh_graphql(
            "mutation(\$rev: ID!) { deletePullRequestReview(input: " *
            "{pullRequestReviewId: \$rev}) { pullRequestReview { id } } }";
            vars = Dict{String,Any}("rev" => String(review)))
        cache_drop(string("review:", url))
        _invalidate(url)
    end
end

"""Reply to an existing review comment, in its thread."""
function reply_review_comment(url::AbstractString, comment_id, body::AbstractString)
    r, n = _repo_num(url)
    _write() do
        rest("POST", "/repos/$r/pulls/$n/comments";
             body = Dict("body" => String(body), "in_reply_to" => comment_id))
        _invalidate(url)
    end
end

"""Submit a review: `APPROVE`, `REQUEST_CHANGES` or `COMMENT`.

`REQUEST_CHANGES` and `COMMENT` require a body; `APPROVE` does not.
"""
function submit_review(url::AbstractString, event::AbstractString, body::AbstractString)
    r, n = _repo_num(url)
    _write() do
        p = Dict{String,Any}("event" => String(event))
        isempty(strip(body)) || (p["body"] = String(body))
        rest("POST", "/repos/$r/pulls/$n/reviews"; body = p)
        _invalidate(url)
    end
end

"""Add or remove one label. Labels live on the issue, for pull requests too."""
function toggle_label(url::AbstractString, label::AbstractString, add::Bool)
    r, n = _repo_num(url)
    _write() do
        if add
            rest("POST", "/repos/$r/issues/$n/labels";
                 body = Dict("labels" => [String(label)]))
        else
            rest("DELETE", "/repos/$r/issues/$n/labels/$(uri_escape(label))")
        end
        _invalidate(url)
    end
end

"""The open milestones of a repository: `(number, title, due)` rows, the due
date cut to its day or empty. An hour in the cache: the list changes when a
release is cut, and a picker opened twice in an afternoon should not pay
for it twice."""
function milestones(repo::AbstractString; ttl = 3600.0)
    key = string("milestones:", repo)
    hit = cache_get(key, ttl)
    rows = hit === nothing ?
        [OrderedDict{String,Any}("number" => m["number"], "title" => m["title"],
                                 "due" => first(String(something(get(m, "due_on", nothing), "")), 10))
         for m in api_paged("/repos/$repo/milestones"; params = Dict{String,Any}("state" => "open"))] :
        hit[1]
    hit === nothing && cache_put(key, rows)
    [(number = Int(m["number"]), title = String(m["title"]), due = String(get(m, "due", "")))
     for m in rows]
end

"""The names of the labels a repository has, in its own order. Kept as the
milestones are, and for the same reason."""
function repo_labels(repo::AbstractString; ttl = 3600.0)
    key = string("labels:", repo)
    hit = cache_get(key, ttl)
    rows = hit === nothing ?
        String[l["name"] for l in api_paged("/repos/$repo/labels")] : hit[1]
    hit === nothing && cache_put(key, rows)
    String[String(l) for l in rows]
end

"""Put the issue or pull request on a milestone, by number; `nothing` takes it
off whichever it is on."""
function set_milestone(url::AbstractString, number::Union{Nothing,Int})
    r, n = _repo_num(url)
    _write() do
        rest("PATCH", "/repos/$r/issues/$n"; body = Dict("milestone" => number))
        _invalidate(url)
    end
end

"""Assign one login to the issue or pull request, or take them off it. The
same endpoint either way; the verb is the difference."""
function toggle_assignee(url::AbstractString, who::AbstractString, add::Bool)
    r, n = _repo_num(url)
    _write() do
        rest(add ? "POST" : "DELETE", "/repos/$r/issues/$n/assignees";
             body = Dict("assignees" => [String(who)]))
        _invalidate(url)
    end
end

"""Retitle the issue or pull request."""
function set_title(url::AbstractString, title::AbstractString)
    r, n = _repo_num(url)
    _write() do
        rest("PATCH", "/repos/$r/issues/$n"; body = Dict("title" => String(title)))
        _invalidate(url)
    end
end

"""Close the issue or pull request, or reopen it. The issues endpoint takes
both kinds, and a pull request closed this way is closed unmerged."""
function set_open(url::AbstractString, open::Bool)
    r, n = _repo_num(url)
    _write() do
        rest("PATCH", "/repos/$r/issues/$n"; body = Dict("state" => open ? "open" : "closed"))
        _invalidate(url)
    end
end

"""Convert the pull request to a draft, or mark it ready for review. Both are
mutations and nothing else, so this is GraphQL, and it needs the node id,
which one small query answers - not `merge_state`, which asks for the text
of every merge operation to answer the same question."""
function set_draft(url::AbstractString, draft::Bool)
    _write() do
        d = gh_graphql("query(\$u: URI!) { resource(url: \$u) { ... on PullRequest { id } } }";
                       vars = Dict{String,Any}("u" => String(url)))
        id = jstr(jobj(d, :resource), :id)
        id === nothing && error("not a pull request")
        m = draft ? "convertPullRequestToDraft" : "markPullRequestReadyForReview"
        gh_graphql("mutation(\$id: ID!) { $m(input: {pullRequestId: \$id}) { clientMutationId } }";
                   vars = Dict{String,Any}("id" => id))
        _invalidate(url)
    end
end

"""Ask one login - or, with `team`, one team by slug - to review the pull
request, or withdraw the request. A review already given is not a request,
and withdrawing does not remove it."""
function toggle_reviewer(url::AbstractString, who::AbstractString, add::Bool; team::Bool = false)
    r, n = _repo_num(url)
    _write() do
        rest(add ? "POST" : "DELETE", "/repos/$r/pulls/$n/requested_reviewers";
             body = Dict((team ? "team_reviewers" : "reviewers") => [String(who)]))
        _invalidate(url)
    end
end

# --- merging ----------------------------------------------------------------
#
# The end of the loop `A` and `L` stop one step short of: a review that ends in
# "yes" still had to be finished on github.com.
#
# One query answers everything the composer needs, and it asks for the text of
# *every* operation the repo allows rather than only the one about to be used.
# That is not thrift about round trips in general - it is what makes `tab` free:
# the operation is changed while the composer is open, and a request per press
# would make choosing cost more than merging.

"""The three operations, in the order this program prefers them.

Which is *this program's* order and not the repository's, because there is no
repository's to have. See `merge_state`.
"""
const MERGE_METHODS = ("SQUASH", "MERGE", "REBASE")

"GitHub's own wording for each, since its button is the thing being recognised."
merge_label(m::AbstractString) = m == "SQUASH" ? "squash and merge" :
                                 m == "REBASE" ? "rebase and merge" :
                                                 "create a merge commit"

# `squashh`/`squashb`, `mergeh`/`mergeb`, `rebaseh`/`rebaseb`. Rebase is asked
# for with the rest and always answers with two empty strings - see below.
const _MERGE_TEXT = join(
    string(lowercase(m), "h: viewerMergeHeadlineText(mergeType: ", m, ")\n      ",
           lowercase(m), "b: viewerMergeBodyText(mergeType: ", m, ")\n      ")
    for m in MERGE_METHODS)

"""
    merge_state(url) -> nt, or nothing when the url names no pull request

Everything `M` needs: what may be done, what each way of doing it would write,
and whether it can be done at all.

`text` is GitHub's own two boxes - `viewerMergeHeadlineText` and
`viewerMergeBodyText` - which already honour the repository's squash-title and
squash-message settings, so the message this program offers is the message the
web UI would have offered. **Rebasing has no message at all**: both come back
empty even on a repository that allows it, because the commits are replayed as
they were written rather than joined into a new one.

`default` is `first(methods)`, and it is not GitHub's answer, because GitHub
has no repository-level answer to give. `Repository.viewerDefaultMergeMethod` is
the only field of that type in the whole schema and it is *viewer*-scoped: it
reports what you last merged with there, which is why the identical allowed pair
answers `SQUASH` on `JuliaLang/julia` and `MERGE` on `JuliaCI/julia-buildkite`.
A default that drifts with your own history is not a repository's default, so
this one is ours, stated as ours, and the same everywhere. TODO.md has the
measurements.

Cached briefly, and the freshness that matters is not the cache's to keep: `oid`
goes back to the mutation as `expectedHeadOid`, so a commit pushed while the
message was being written is refused by GitHub rather than merged over.

`stack` is whether the pull request is in a stack. One in a stack is merged
through it, on github.com or by `gh stack merge`, and `mergePullRequest`
refuses it - the bottom one too - while `mergeable` and `mergeStateStatus` say
`MERGEABLE` and `CLEAN` of it.

`review`, `unresolved`, `threads_rule`, `checks_failing` and `checks_waiting`
are what can be seen of *why* a `BLOCKED` one is, which GitHub does not say:
`reviewDecision`; the review threads not yet resolved, and whether the base
branch's rulesets require them resolved (`"yes"`, `"no"`, or `""` for no
ruleset saying); and the required checks on the head that failed, and that
have not finished - or not started, for a check a ruleset requires by name
that has not reported at all. A ruleset is readable by anyone who can read
the repository, and so is a check's `isRequired`; classic branch protection
is not - even an admin's `gh` token is refused it - so under it whether
conversations must be resolved is not known. libuv/libuv requires it that
way: every one of its open pull requests with an unresolved thread and no
other reason was `BLOCKED`, and none was `CLEAN` (2026-12-08). See
`blocked_why`.

An entry older than `ttl` but younger than `keep` is handed back only when it
says CONFLICTING. That answer holds until somebody rebases, and being late to
see it cleared costs nothing; a clean answer that has gone wrong is the one
nobody notices, so past `ttl` it is not shown and the question is asked again.
"""
merge_key(url::AbstractString) = string("merge:", url)

"Is a cache hit under `merge_key` one to show, at `ttl`? See `merge_state`."
merge_usable(hit, ttl) =
    hit !== nothing && (hit[2] <= ttl || jstr(hit[1], :mergeable) == "CONFLICTING")

function merge_state(url::AbstractString; ttl = 30.0, keep = ttl)
    key = merge_key(url)
    hit = cache_get(key, ttl; keep_s = keep)
    hit !== nothing && merge_usable(hit, ttl) && return _merge_shape(hit[1])
    m = match(r"/pull/(\d+)", url)
    num = m === nothing ? 0 : parse(Int, something(m[1]))
    d = gh_graphql(
        "query(\$u: URI!, \$n: Int!) { resource(url: \$u) { ... on PullRequest {\n" *
        "      id state isDraft mergeable mergeStateStatus\n" *
        "      headRefOid baseRefName commits { totalCount } stack { number }\n" *
        "      reviewDecision reviewThreads(first: 100) { nodes { isResolved } }\n" *
        "      baseRef { rules(first: 50) { nodes { parameters {\n" *
        "        ... on PullRequestParameters { requiredReviewThreadResolution }\n" *
        "        ... on RequiredStatusChecksParameters { requiredStatusChecks { context } }\n" *
        "      } } } }\n" *
        "      tip: commits(last: 1) { nodes { commit { statusCheckRollup { contexts(first: 100) {\n" *
        "        nodes { ... on CheckRun { name status conclusion isRequired(pullRequestNumber: \$n) }\n" *
        "                ... on StatusContext { context state isRequired(pullRequestNumber: \$n) } }\n" *
        "      } } } } }\n" *
        "      author { login ... on User { id name email } ... on Bot { id } }\n      " *
        _MERGE_TEXT *
        "repository { mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed }\n" *
        "  } } }";
        vars = Dict{String,Any}("u" => String(url), "n" => num))
    r = jobj(d, :resource)
    id = jstr(r, :id)
    id === nothing && return nothing
    rp = jobj(r, :repository)
    au = jobj(r, :author)
    allowed = String[m for m in MERGE_METHODS
                     if jbool(rp, m == "SQUASH" ? :squashMergeAllowed :
                                  m == "MERGE" ? :mergeCommitAllowed : :rebaseMergeAllowed, false)]
    txt = OrderedDict{String,Any}(
        m => OrderedDict{String,Any}(
            "headline" => jstr(r, Symbol(lowercase(m), "h"), ""),
            "body" => jstr(r, Symbol(lowercase(m), "b"), ""))
        for m in allowed)
    unresolved = count(t -> jbool(t, :isResolved) === false,
                       jlist(jobj(r, :reviewThreads), :nodes))
    params = [jobj(n, :parameters) for n in jlist(jobj(jobj(r, :baseRef), :rules), :nodes)]
    tr = [b for b in (jbool(p, :requiredReviewThreadResolution) for p in params) if b !== nothing]
    threads_rule = any(tr) ? "yes" : isempty(tr) ? "" : "no"
    (checks_failing, checks_waiting) = required_checks(
        r, String[c for p in params for c in (jstr(x, :context, "")
                                              for x in jlist(p, :requiredStatusChecks))
                  if !isempty(c)])
    v = OrderedDict{String,Any}(
        "id" => id, "oid" => jstr(r, :headRefOid, ""),
        "state" => jstr(r, :state, ""),
        "draft" => jbool(r, :isDraft, false),
        "mergeable" => jstr(r, :mergeable, "UNKNOWN"),
        "status" => jstr(r, :mergeStateStatus, "UNKNOWN"),
        "base" => jstr(r, :baseRefName, ""),
        "commits" => jint(jobj(r, :commits), :totalCount, 0),
        "stack" => jobj(r, :stack) !== nothing,
        "review" => jstr(r, :reviewDecision, ""), "unresolved" => unresolved,
        "threads_rule" => threads_rule,
        "checks_failing" => checks_failing, "checks_waiting" => checks_waiting,
        "methods" => allowed, "text" => txt,
        "author" => jstr(au, :login, ""), "author_id" => jstr(au, :id, ""),
        "author_name" => jstr(au, :name, ""), "author_email" => jstr(au, :email, ""))
    cache_put(key, v)
    _merge_shape(v)
end

"""What `merge_state` answers, and what the pane holds as `st.merge`. A type
of its own so that the field is not `Any`; `merge_info` makes one, with the
defaults a test leaves out.

`author` is who opened it, as `(login, node id, profile name, public email)`:
what `merge_author` needs to ask after them, carried here because this query
is answering anyway and the node id is the one thing a commit history can be
filtered by."""
const MergeInfo = @NamedTuple{id::String, oid::String, state::String, draft::Bool,
                              mergeable::String, status::String, base::String,
                              commits::Int, stack::Bool, methods::Vector{String},
                              text::Dict{String,Tuple{String,String}},
                              author::NTuple{4,String},
                              review::String, unresolved::Int, threads_rule::String,
                              checks_failing::Int, checks_waiting::Int}
merge_info(; id = "", oid = "", state = "", draft = false, mergeable = "UNKNOWN",
           status = "UNKNOWN", base = "", commits = 0, stack = false, methods = String[],
           text = Dict{String,Tuple{String,String}}(), author = ("", "", "", ""), review = "", unresolved = 0, threads_rule = "",
           checks_failing = 0, checks_waiting = 0) =
    MergeInfo((id, oid, state, draft, mergeable, status, base, commits, stack, methods, text,
               author, review, unresolved, threads_rule, checks_failing, checks_waiting))

"""The required checks on a pull request's head, as `(failing, waiting)`, off
`merge_state`'s answer `r`: each counted once by its name - a check that ran
twice, for two events, is one requirement - at the worse of its runs. Waiting
is not finished, and also not started: a name in `wanted`, what a ruleset
requires, with no run at all, which GitHub lists nowhere else."""
function required_checks(r, wanted::Vector{String})
    cs = jlist(jobj(r, :tip), :nodes)
    roll = jobj(jobj(length(cs) == 1 ? cs[1] : nothing, :commit), :statusCheckRollup)
    worst = Dict{String,Int}()          # 0 passed, 1 waiting, 2 failing
    seen = Set{String}()
    for c in jlist(jobj(roll, :contexts), :nodes)
        name = something(jstr(c, :name), jstr(c, :context), "")
        push!(seen, name)
        jbool(c, :isRequired) === true || continue
        st = jstr(c, :status)
        how = if st !== nothing         # a check run
            st != "COMPLETED" ? 1 :
                jstr(c, :conclusion, "") in ("SUCCESS", "NEUTRAL", "SKIPPED") ? 0 : 2
        else                            # a commit status
            s = jstr(c, :state, "")
            s == "SUCCESS" ? 0 : s in ("PENDING", "EXPECTED") ? 1 : 2
        end
        worst[name] = max(get(worst, name, 0), how)
    end
    for w in wanted
        w in seen || (worst[w] = 1)
    end
    (count(==(2), values(worst)), count(==(1), values(worst)))
end

"Both a fresh fetch and a cache hit reach the caller in the same shape."
_merge_shape(v) = merge_info(id = something(jstr(v, :id)), oid = something(jstr(v, :oid)),
                             state = something(jstr(v, :state)),
                             draft = jbool(v, :draft, false),
                             mergeable = something(jstr(v, :mergeable)),
                             status = something(jstr(v, :status)),
                             base = something(jstr(v, :base)),
                             commits = something(jint(v, :commits)),
                             stack = jbool(v, :stack, false),
                             methods = String[String(m) for m in jlist(v, :methods)],
                             text = merge_text(jobj(v, :text)),
                             author = (jstr(v, :author, ""), jstr(v, :author_id, ""),
                                       jstr(v, :author_name, ""), jstr(v, :author_email, "")),
                             review = jstr(v, :review, ""),
                             unresolved = jint(v, :unresolved, 0),
                             threads_rule = jstr(v, :threads_rule, ""),
                             checks_failing = jint(v, :checks_failing, 0),
                             checks_waiting = jint(v, :checks_waiting, 0))

"The messages under `text`, by method, off either a fetch or the cache."
function merge_text(t)
    out = Dict{String,Tuple{String,String}}()
    t === nothing && return out
    for (k, m) in pairs(t)
        out[String(k)] = (jstr(m, :headline, ""), jstr(m, :body, ""))
    end
    out
end

"""Who a commit is put down as written by: one email when it is what GitHub
will write, and otherwise every one it might be, likeliest first - none when
there is nothing to go on."""
const MergeAuthor = @NamedTuple{name::String, emails::Vector{String}, sure::Bool}

"""
    merge_author(url, ms) -> MergeAuthor, or nothing

Who a squash of it will say wrote it: whoever opened the pull request. The
one operation this is asked for - a merge commit is by whoever merges it,
which is you, and a rebase keeps each commit's author, and neither is news.

No field of the API says, and github.com shows it only because the page is
the one asking. The name is the account's profile name, or its login. The
email is the account's *primary* one - not its public one, and not the one
on its commits - or its `users.noreply` address when it keeps its email
private; and nobody else's primary email is readable.

What is readable is the last commit GitHub itself wrote for them on the same
branch - committed by `noreply@github.com` - whose author email is the one it
chose then, and that is the answer, `sure`. It is stale only if they have
changed their primary email since. Without one, it is any of several, and
all of them are listed, likeliest first: the emails their own commits carry,
then their public profile email, then their `users.noreply` address. The
public one is not first because it need not be the primary (julia#65524:
public `hello@f4rel.dev`, squashed as the email on the commits), and not left
out because it often is (libuv#5492: commits by the noreply address, squashed
as the public one). The noreply address is last and always there - made from
the account's id when no commit carries it - since it is what GitHub uses
for an account that keeps its email private, and on a commit it is only
what somebody's git was set to.

One query, made when `M` is pressed and not with `merge_state`, which the
metadata pane asks behind every open pull request it shows. Cached for ten
minutes: who the people are does not change while a message is written.
Nothing at all - no request - for a `merge_state` answer without the node id
in it, which is a cache entry from before it was asked for.
"""
function merge_author(url::AbstractString, ms)::Union{Nothing,MergeAuthor}
    (login, id, name, public) = ms.author
    isempty(id) && return nothing
    key = string("mergeauthor:", url)
    hit = cache_get(key, 600.0)
    d = if hit === nothing
        v = gh_graphql(
            "query(\$u: URI!, \$a: ID!) { who: node(id: \$a) { ... on User { databaseId } }\n" *
            "  resource(url: \$u) { ... on PullRequest {\n" *
            "  commits(first: 100) { nodes { commit { author { email user { login } } } } }\n" *
            "  baseRef { target { ... on Commit {\n" *
            "    history(first: 20, author: {id: \$a}) { nodes { author { email } committer { email } } }\n" *
            "  } } } } } }"; vars = Dict{String,Any}("u" => String(url), "a" => id))
        cache_put(key, v)
    else
        hit[1]
    end
    r = jobj(d, :resource)
    ns = jlist(jobj(jobj(jobj(r, :baseRef), :target), :history), :nodes)
    nm = isempty(name) ? login : name
    for n in ns
        jstr(jobj(n, :committer), :email, "") == "noreply@github.com" || continue
        e = jstr(jobj(n, :author), :email, "")
        isempty(e) || return (name = nm, emails = [e], sure = true)
    end
    # Every email their own commits carry, the branch's and then the pull
    # request's, in that order; then the public one; then the noreply ones.
    own = String[jstr(jobj(n, :author), :email, "") for n in ns]
    for n in jlist(jobj(r, :commits), :nodes)
        c = jobj(jobj(n, :commit), :author)
        jstr(jobj(c, :user), :login, "") == login && push!(own, jstr(c, :email, ""))
    end
    noreply(e) = endswith(lowercase(e), "@users.noreply.github.com")
    es = String[e for e in own if !isempty(e) && !noreply(e)]
    isempty(public) || push!(es, public)
    append!(es, (e for e in own if noreply(e)))
    uid = jint(jobj(d, :who), :databaseId, 0)
    any(noreply, es) || uid == 0 ||
        push!(es, string(uid, "+", login, "@users.noreply.github.com"))
    (name = nm, emails = unique(lowercase, es), sure = false)
end

"""Merge it, with the message that was written for it.

`headline` and `body` go nowhere on a rebase, which has neither - sending them
would be describing a commit that is not going to be made.

`oid` is the head the message was written against. It goes as `expectedHeadOid`,
so a merge cannot land on work that arrived while the composer was open: the
mutation is refused instead, which is the one failure here worth having.
"""
function merge_pr(url::AbstractString, id::AbstractString, method::AbstractString,
                  headline::AbstractString, body::AbstractString,
                  oid::AbstractString)
    _write() do
        rebase = method == "REBASE"
        gh_graphql(
            "mutation(\$pr: ID!, \$m: PullRequestMergeMethod!, \$oid: GitObjectID!, " *
            "\$headline: String, \$body: String) " *
            "{ mergePullRequest(input: {pullRequestId: \$pr, mergeMethod: \$m, " *
            "expectedHeadOid: \$oid, commitHeadline: \$headline, commitBody: \$body}) " *
            "{ pullRequest { merged } } }";
            vars = Dict{String,Any}("pr" => String(id), "m" => String(method),
                                    "oid" => String(oid),
                                    "headline" => rebase ? nothing : String(headline),
                                    "body" => rebase ? nothing : String(body)))
        _invalidate(url)
    end
end

"""Every review comment on a pull request, unabridged.

Separate from `thread`, which merges review comments into the chronological
list and then keeps only the most recent few. The diff pane wants all of them
regardless of age - a comment is placed by where it points, not by when it was
written - and wants the anchoring fields `thread` has no use for: `path`,
`line`/`original_line`, `side` and `in_reply_to_id`.
"""
function review_comments(url::AbstractString; ttl = 300.0)
    key = string("reviewcomments:", url)
    hit = cache_get(key, ttl)
    hit === nothing || return [OrderedDict{String,Any}(String(k) => v for (k, v) in c)
                               for c in hit[1]]
    parts = split(url, '/')
    owner_repo = join(parts[4:5], '/')
    num = parts[end]
    cs = api_paged("/repos/$owner_repo/pulls/$num/comments"; confirm = false)
    sort!(cs; by = c -> String(get(c, "created_at", "")))
    cache_put(key, cs)
    cs
end

"The selection on a pull request that [`resolved_ids`](@ref) reads."
const RESOLVED_THREADS = "reviewThreads(first: 100) { nodes { isResolved " *
                         "comments(first: 100) { nodes { databaseId } } } }"

"The ids of the review comments in a resolved thread, off an answer to `RESOLVED_THREADS`."
function resolved_ids(d)
    out = Int[]
    for t in jnodes(jobj(d, :resource), :reviewThreads)
        jbool(t, :isResolved, false) || continue
        for c in jnodes(t, :comments)
            id = jint(c, :databaseId)
            id === nothing || push!(out, id)
        end
    end
    out
end

"""Which review comments belong to a thread somebody has resolved.

Resolution is a property of the *thread*, and the REST comment carries no trace
of it - `/pulls/{n}/comments` will hand you a conversation settled six weeks ago
in exactly the shape of one waiting for an answer. Only GraphQL knows, so this
is one query for the whole pull request, cached beside the comments themselves.

Returns the comment ids, not the threads: the diff places comments, and matching
by id is what lets a REST comment be recognised as part of a settled thread.

Bounded at 100 threads of 100 comments. Past that the tail reads as unresolved,
which is the safe way round - an unresolved comment shown is noise, a resolved
one hidden that was not resolved is a remark nobody answers.
"""
function resolved_comments(url::AbstractString; ttl = 300.0)
    key = string("resolved:", url)
    hit = cache_get(key, ttl)
    hit === nothing || return Set{Int}(Int(x) for x in hit[1])
    out = try
        resolved_ids(gh_graphql(
            "query(\$u: URI!) { resource(url: \$u) { ... on PullRequest { " *
            RESOLVED_THREADS * " } } }";
            vars = Dict{String,Any}("u" => String(url))))
    catch
        return Set{Int}()          # unknown, so nothing is hidden
    end
    cache_put(key, out)
    Set{Int}(out)
end

"""One reviewer's standing verdict: the latest, when it was given, and whether
they can push to the repository - whether GitHub counts it, that is."""
const Review = @NamedTuple{login::String, state::String, at::String, push::Bool}

"""Every review on a pull request, oldest first, a page of a hundred at a time.

GraphQL and not REST's `pulls/N/reviews`, which does not say who can push:
its `author_association` is whether they are in the organisation, and a member
may have no write access here. And not `latestReviews`, which is one a person
already but leaves people out - it answered nobody for julia#49749, which has
95 reviews by six (2026-12-10).
"""
function pr_reviews(url::AbstractString)
    out, cursor = Any[], nothing
    while true
        d = gh_graphql(
            "query(\$u: URI!, \$c: String) { resource(url: \$u) { ... on PullRequest {\n" *
            "  reviews(first: 100, after: \$c) { pageInfo { hasNextPage endCursor }\n" *
            "    nodes { id state submittedAt authorCanPushToRepository author { login } } }\n" *
            "} } }"; vars = Dict{String,Any}("u" => String(url), "c" => cursor))
        rs = jobj(jobj(d, :resource), :reviews)
        append!(out, jlist(rs, :nodes))
        p = jobj(rs, :pageInfo)
        cursor = jbool(p, :hasNextPage, false) ? jstr(p, :endCursor) : nothing
        cursor === nothing && return out
    end
end

"""
    standing_reviews(revs, me) -> (reviews, pending)

What `pr_reviews` answered, as one `Review` a person, and the node id of a
draft of yours or `""`. GitHub shows a draft to nobody but its author, and it
is picked up here because the request is already being made; it is not the
authority on the count, only on the draft being there - see `itemmeta`.
"""
function standing_reviews(revs, me::AbstractString)
    latest, pending = OrderedDict{String,Review}(), ""
    for r in revs
        st = jstr(r, :state, "")
        who = jstr(jobj(r, :author), :login, "?")
        if st == "PENDING" && who == me
            pending = jstr(r, :id, "")
            continue
        end
        # A later COMMENTED does not undo an APPROVED or a CHANGES_REQUESTED.
        prev = get(latest, who, nothing)
        (st == "COMMENTED" && prev !== nothing && prev.state != "COMMENTED") && continue
        latest[who] = (login = who, state = st, at = jstr(r, :submittedAt, ""),
                       push = jbool(r, :authorCanPushToRepository, true))
    end
    (collect(values(latest)), pending)
end

"""
    itemmeta(url, is_pr) -> (requested, teams, assignees, pending, fork, default, reviews)

Who was asked to review, who has, who it is assigned to, whether a draft
review of yours is sitting on it, where its head lives and what its
repository merges into by default.

Fetched for the selected item only, on demand. The heavy GraphQL query carries
reviews already, but the light query the bulk lanes use does not - so anything
reached through the mention or firehose lanes has none, which is most of the
list. Widening the light query would pay for ~2000 items to answer a question
about the one on screen; this pays for the one.

`reviews` is per person, latest state wins: GitHub keeps every submission, so a
reviewer who approved after requesting changes appears twice and the earlier
verdict is not the one that counts. COMMENTED never overrides a verdict. Each
says whether its author can push, which is whether GitHub counts it.
"""
meta_key(url::AbstractString) = string("itemmeta:", url)

function itemmeta(url::AbstractString, is_pr::Bool; ttl = 300.0, keep = ttl,
                  state = review_state)
    key = meta_key(url)
    hit = cache_get(key, ttl; keep_s = keep)
    hit === nothing || return _meta_shape(hit[1])
    parts = split(url, '/')
    owner_repo = join(parts[4:5], '/')
    num = parts[end]
    kind = is_pr ? "pulls" : "issues"
    # Started before the head is asked and read after, so the two requests
    # are the slower of them and not the sum, as in `thread`.
    revs = is_pr ? @async(pr_reviews(url)) : nothing
    head = api_get("/repos/$owner_repo/$kind/$num")[1]
    assignees = String[jstr(a, :login, "?") for a in jlist(head, :assignees)]
    requested, teams, reviews = String[], String[], Review[]
    pending, fork, default = "", "", ""
    if is_pr
        # And what the base repository merges into by default, off the same
        # answer: a pull request against `v1.x` or `release-1.12` is one that
        # will not land on the branch everything else does, and the pane says
        # so beside the base rather than leaving it to be noticed.
        default = jstr(jpath(head, :base, :repo), :default_branch, "")
        # And kept by repository: what a branch nobody has opened a pull
        # request from is measured against (`repo_default`).
        isempty(default) || cache_put(Worklog.repo_default_key(owner_repo), default)
        # Where the head branch lives, when that is not here: the lanes carry
        # the branch name and not its repository, and `owner:branch` is the
        # half of the name that says which checkout it can be fetched from.
        # `head.repo` is null once a fork is deleted, and then there is no
        # name to say.
        full = jstr(jpath(head, :head, :repo), :full_name)
        full === nothing || full == owner_repo || (fork = full)
        for r in jlist(head, :requested_reviewers)
            push!(requested, jstr(r, :login, "?"))
        end
        for t in jlist(head, :requested_teams)
            push!(teams, something(jstr(t, :slug), jstr(t, :name), "?"))
        end
        reviews, pending = standing_reviews(waited(revs::Task), Worklog.login())
    end
    # A draft's count, from the query that carries it, into the entry the
    # browser reads it from (`known_review`). Asked here, off the loop, and
    # only when there is a draft - usually there is not - so the pane never
    # says `0` of a draft it did not write. A failure keeps whatever was
    # known: this is the item's metadata, and the draft is beside the point.
    if !isempty(pending)
        try
            state(url)
        catch
        end
    end
    v = OrderedDict{String,Any}(
        "requested" => requested, "teams" => teams, "assignees" => assignees,
        "pending" => pending, "fork" => fork, "default" => default,
        "reviews" => [OrderedDict{String,Any}("login" => r.login, "state" => r.state,
                                              "at" => r.at, "push" => r.push)
                      for r in reviews])
    cache_put(key, v)
    _meta_shape(v)
end

"""What `itemmeta` answers, and what the pane holds as `st.meta`. A type of
its own so that the field is not `Any`, and every read of it a dynamic call;
`item_meta` makes one, with the defaults a test leaves out - and a cache entry
from before a field existed, through `_meta_shape`."""
const ItemMeta = @NamedTuple{requested::Vector{String}, teams::Vector{String},
                             assignees::Vector{String}, pending::String, fork::String,
                             default::String, reviews::Vector{Review}}
item_meta(; requested = String[], teams = String[], assignees = String[], pending = "",
          fork = "", default = "", reviews = Review[]) =
    ItemMeta((requested, teams, assignees, pending, fork, default, reviews))

"Both a fresh fetch and a cache hit reach the caller in the same shape."
_meta_shape(@nospecialize(v)) =
    item_meta(requested = jstrs(v, :requested),
              teams = jstrs(v, :teams),
              assignees = jstrs(v, :assignees),
              pending = jstr(v, :pending, ""),
              fork = jstr(v, :fork, ""),
              default = jstr(v, :default, ""),
              reviews = Review[(login = jstr(r, :login, ""),
                                state = jstr(r, :state, ""),
                                at = jstr(r, :at, ""),
                                push = jbool(r, :push, true))
                               for r in jlist(v, :reviews)])

end # module Events
