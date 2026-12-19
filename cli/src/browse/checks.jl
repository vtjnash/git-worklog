
# --- CI checks --------------------------------------------------------------

"""How a check state is drawn. Anything unrecognised gets no colour, which is
the honest answer for a state this program has never seen.

The three verdicts (`ci_verdict`) and nothing of its own: a green check is
settled, a red one is blocking, and one still running is being waited on - the
same question the review decision and the mergeable state answer, so the same
colours. Cancelled, skipped and neutral are dim, being the states that say
nothing happened.

A function rather than the `Dict` it was, for the reason `rev_mark` is one: a
`Dict` of colours is built when the module loads and the theme is read after.
"""
function ci_color(state::AbstractString)
    v = ci_verdict(state)
    v === :other || return verdict_color(v)
    uppercase(state) in ("CANCELLED", "SKIPPED", "NEUTRAL", "STALE", SOFT_FAILED) ?
        THEME.dim : Face()
end
verdict_color(v::Symbol) =
    v === :passed ? THEME.settled : v === :failing ? THEME.blocked :
    v === :pending ? THEME.waiting : THEME.dim

"""The state of a row made here, for jobs that failed where the pipeline allows
it and that no status on GitHub mentions."""
const SOFT_FAILED = "SOFT_FAILED"

"A state in words: `TIMED_OUT` is `timed out`."
state_word(s::AbstractString) = s == "?" ? "unknown" : replace(lowercase(s), '_' => ' ')

"""What a check is part of: the workflow of a GitHub Actions job, the pipeline of
a Buildkite group, or `""`. A build's own status names its pipeline already."""
function check_group(x::CheckContext)
    isempty(x.group) || return x.group
    b = bk_parse(x.url)
    b === nothing ? "" : b.pipeline
end

"""A check as its row says it: `CI-win / test-mingw-i686`, as GitHub writes it,
and after it what the section it is under does not say - the event, where the
same job ran for two, and a state other than the plain one."""
function check_label(x::CheckContext, twice::Bool)
    g = check_group(x)
    plain = uppercase(x.state) in ("SUCCESS", "FAILURE", "PENDING")
    out = row(isempty(g) || x.name == g || endswith(x.name, "/" * g) ? x.name :
              string(g, " / ", x.name))
    twice && !isempty(x.event) && (out = out * faced(string("  (", x.event, ")"), THEME.dim))
    plain ? out : out * faced("  " * state_word(x.state), THEME.dim)
end

"""The check in `cs` a failed job of build `b` is listed under: the one that
points at it or is named for its group, or the build's own. 0 for none."""
function job_owner(cs::Vector{CheckContext}, b, j::BkJob)
    whole = 0
    for (i, x) in enumerate(cs)
        p = bk_parse(x.url)
        (p === nothing || bk_key(p) != bk_key(b)) && continue
        id = bk_jobid(x.url)
        isempty(id) ? (whole = i) :
            (id == j.id || (!isempty(j.group) && x.name == j.group)) && return i
    end
    whole
end

"""Each check, what is said twice taken out (`distinct_checks`), with the failed
jobs behind it.

A rollup of FAILURE says nothing about which of sixty jobs broke, so a Buildkite
build is asked for its failed jobs and each goes under the status of its own
group. A group no status was posted for - one allowed to fail has none - gets a
row made here, so that nothing that failed goes unlisted.
"""
function checks_with_jobs(contexts::Vector{CheckContext})
    cs = distinct_checks(contexts)
    jobs = [Tuple{BkBuild,BkJob}[] for _ in cs]
    builds = Dict{String,BkBuild}()
    for x in cs
        b = bk_parse(x.url)
        (b === nothing || haskey(builds, bk_key(b))) && continue
        builds[bk_key(b)] = b
        made = Dict{String,Int}()
        for j in bk_failed(bk_jobs(b))
            i = job_owner(cs, b, j)
            if i == 0
                i = get(made, j.group, 0)
                if i == 0
                    push!(cs, (name = isempty(j.group) ? b.pipeline : j.group,
                               state = SOFT_FAILED, url = string(bk_url(b), "#", j.id),
                               group = "", event = ""))
                    push!(jobs, Tuple{BkBuild,BkJob}[])
                    i = made[j.group] = length(cs)
                end
                # Red as soon as one of them counts.
                j.soft || (cs[i] = merge(cs[i], (state = "FAILURE",)))
            end
            push!(jobs[i], (b, j))
        end
    end
    (cs, jobs)
end

"A failed job, under the check it failed; `l` fetches its log."
function job_node(b::BkBuild, j::BkJob)
    word = j.soft ? "soft fail" : j.state == "finished" ? "failed" : state_word(j.state)
    n = Node(faced(rowpad(word, 10), j.soft ? THEME.dim : THEME.blocked) * j.name *
             (j.exit === nothing ? "" : string("  (exit ", j.exit, ")")),
             "press l to fetch this job's log", :plain, false, 2)
    n.meta["bk"] = b
    n.meta["job"] = j.id
    n.meta["url"] = string(bk_url(b), "#", j.id)
    n
end

"""Checks for an item: a block per verdict, failing first, then pending, then
passed; in each the checks of one workflow or pipeline together, and under a
Buildkite one the jobs that failed.

What passed is folded to its count when there is anything else to read.
"""
function check_nodes(it::Item; fresh::Bool = false)
    it.is_pr || return [Node(string("no checks - this is ", not_pr(it)), "", :plain, true)]
    # The same window as the thread: an old tally goes up at once and is
    # re-read behind, rather than the pane pausing on a two-minute TTL.
    c = check_contexts(it.repo, it.number;
                       ttl = fresh ? 0.0 : CACHE_FRESH[], keep = fresh ? 0.0 : CACHE_KEEP[])
    stale = cache_age(checks_key(it.repo, it.number)) > CACHE_FRESH[]
    (cs, jobs) = checks_with_jobs(c.contexts)
    verdicts = Symbol[ci_verdict(x.state) for x in cs]
    groups = String[check_group(x) for x in cs]
    order = sortperm([(lowercase(g), lowercase(x.name), x.event) for (g, x) in zip(groups, cs)])
    ns = Node[]
    for v in VERDICTS
        mine = Int[i for i in order if verdicts[i] === v]
        isempty(mine) && continue
        word = v === :other ?
               join(unique(String[state_word(cs[i].state) for i in mine]), ", ") : String(v)
        push!(ns, Node(faced(string(ci_mark(v), " ", length(mine), " ", word), verdict_color(v)),
                       "", :plain, v !== :passed || length(mine) == length(cs)))
        for i in mine
            x = cs[i]
            twice = any(k -> k != i && cs[k].name == x.name && groups[k] == groups[i] &&
                             cs[k].event != x.event, eachindex(cs))
            # Its body is its url, folded, unless it has jobs to open onto.
            has = !isempty(jobs[i])
            n = Node(faced(ci_mark(v), ci_color(x.state)) * " " * check_label(x, twice),
                     has ? "" : x.url, :plain, has, 1)
            isempty(x.url) || (n.meta["url"] = x.url)
            push!(ns, n)
            for (b, j) in jobs[i]
                push!(ns, job_node(b, j))
            end
        end
    end
    isempty(ns) && push!(ns, Node("no checks reported", "", :plain, true))
    stale && (ns[1].meta["stale"] = true)
    age = cache_age(checks_key(it.repo, it.number))
    isfinite(age) && (ns[1].meta["asof"] = time() - age)
    ns
end
