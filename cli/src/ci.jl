# CI status, and Buildkite drill-down.
#
# The rollup on an item is one word - FAILURE tells you nothing about which of
# sixty jobs broke. GitHub's checks give per-context state, and for Julia the
# interesting ones point at Buildkite, whose build page frontend serves two
# JSON endpoints anonymously. That is enough to name the failing jobs and pull
# their logs without a sign-in.

"""Per-check state for an item's head commit.

One GraphQL round trip, cached: the metadata pane asks for it every time the
selection moves, and holding `j` down should not be a request per row. `keep`
is how old an entry may be and still be handed back - the caller that passes
one is showing it while a re-read runs behind, and asks `cache_age` which.
"""
checks_key(repo::AbstractString, number::Integer) = string("checks:", repo, "#", number)

function check_contexts(repo::AbstractString, number::Integer; ttl = 120.0, keep = ttl)
    key = checks_key(repo, number)
    hit = cache_get(key, ttl; keep_s = keep)
    hit === nothing || return _checks_shape(hit[1])
    owner, name = split(String(repo), '/')
    q = """
    query(\$owner:String!,\$name:String!,\$num:Int!) {
      repository(owner:\$owner, name:\$name) {
        pullRequest(number:\$num) {
          commits(last:1) { nodes { commit { statusCheckRollup {
            state
            contexts(first:100) { nodes {
              __typename
              ... on CheckRun { name conclusion status detailsUrl
                                checkSuite { workflowRun { event workflow { name } } } }
              ... on StatusContext { context state targetUrl }
            } }
          } } } }
        }
      }
    }"""
    out = try
        d = gh_graphql(q; vars = Dict{String,Any}("owner" => String(owner), "name" => String(name),
                                                  "num" => Int(number)))
        cs = jnodes(jpath(d, :repository, :pullRequest), :commits)
        roll = isempty(cs) ? nothing : jpath(first(cs), :commit, :statusCheckRollup)
        roll === nothing ? (state = "NONE", contexts = []) :
            (state = jstr(roll, :state, ""),
             contexts = [(name = something(jstr(c, :name), jstr(c, :context), "?"),
                          # A check run has no conclusion until it has finished,
                          # and says `IN_PROGRESS` or `QUEUED` in its status.
                          state = something(jstr(c, :conclusion), jstr(c, :state),
                                            jstr(c, :status), "?"),
                          url = something(jstr(c, :detailsUrl), jstr(c, :targetUrl), ""),
                          group = jstr(jpath(c, :checkSuite, :workflowRun, :workflow), :name, ""),
                          event = jstr(jpath(c, :checkSuite, :workflowRun), :event, ""))
                         for c in jnodes(roll, :contexts)])
    catch e
        (state = "ERROR", contexts = [(name = "could not fetch checks: " *
                                              first(sprint(showerror, e), 120),
                                       state = "?", url = "", group = "", event = "")])
    end
    cache_put(key, out)
    _checks_shape(out)
end

"""One check of a pull request's head: its name, its state, where it is shown,
and for a GitHub Actions job the workflow it is in and the event that ran it."""
const CheckContext = @NamedTuple{name::String, state::String, url::String,
                                 group::String, event::String}

"""What `check_contexts` answers, and what the pane holds as `st.checks`: the
rollup's state and every check under it. A type of its own so that the field
holding it is not `Any`, and every read of it a dynamic call; `checks_of`
makes one, with the defaults a test leaves out."""
const Checks = @NamedTuple{state::String, contexts::Vector{CheckContext}}
checks_of(; state = "", contexts = CheckContext[]) = Checks((state, contexts))

"Both a fresh fetch and a cache hit reach the caller in the same shape."
_checks_shape(v) =
    checks_of(state = jstr(v, :state, ""),
              contexts = CheckContext[
                  (name = jstr(c, :name, "?"), state = jstr(c, :state, "?"),
                   url = jstr(c, :url, ""), group = jstr(c, :group, ""),
                   event = jstr(c, :event, ""))
                  for c in jlist(v, :contexts)])

"A Buildkite build, as its url names it."
const BkBuild = @NamedTuple{org::String, pipeline::String, build::String}

"The build a Buildkite URL is in, or nothing."
function bk_parse(url::AbstractString)
    m = match(r"buildkite\.com/([^/]+)/([^/]+)/builds/(\d+)", String(url))
    m === nothing ? nothing : (org = String(something(m[1])), pipeline = String(something(m[2])),
                               build = String(something(m[3])))
end

bk_url(b) = "https://buildkite.com/$(b.org)/$(b.pipeline)/builds/$(b.build)"

"The build as one string: what its jobs are cached by, and two urls compared by."
bk_key(b) = string(b.org, "/", b.pipeline, "/", b.build)

"""The job a Buildkite url points at, or `""` for the build whole. The status of a
*group* of steps points at one job in it."""
bk_jobid(url::AbstractString) =
    (i = findfirst('#', url); i === nothing ? "" : String(url[nextind(url, i):end]))

"""What a check's state comes to, and the order they are shown in: what is
broken, what is being waited on, what passed, and what says nothing - skipped,
cancelled, or a state this program has never seen."""
const VERDICTS = (:failing, :pending, :passed, :other)
function ci_verdict(state::AbstractString)
    s = uppercase(state)
    s == "SUCCESS" ? :passed :
    s in ("FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED") ? :failing :
    s in ("PENDING", "EXPECTED", "QUEUED", "IN_PROGRESS", "WAITING", "REQUESTED") ? :pending :
    :other
end
ci_mark(v::Symbol) = v === :failing ? "✗" : v === :pending ? "…" : v === :passed ? "✓" : "·"

"""The checks with what is said twice taken out, which is what the pane lists
and the tally counts.

A Buildkite build posts a status for itself and one for each group of its
steps, so one broken group is two red checks. The build's own goes when a part
of it says the same; it stays when none does - still pending with every group so
far green, or red with no group to blame - since then it is the only one saying
it. And a workflow run once per event of a kind (a label added, then another)
leaves a check per run: those that agree are one, the last. Two that disagree
both stay, since GitHub's rollup is red for either.
"""
function distinct_checks(cs::Vector{CheckContext})
    parts = Set{Tuple{String,Symbol}}()
    for x in cs
        b = bk_parse(x.url)
        b === nothing || isempty(bk_jobid(x.url)) ||
            push!(parts, (bk_key(b), ci_verdict(x.state)))
    end
    out = CheckContext[]
    at = Dict{Tuple{String,String,String,Symbol},Int}()
    for x in cs
        v = ci_verdict(x.state)
        b = bk_parse(x.url)
        b !== nothing && isempty(bk_jobid(x.url)) && (bk_key(b), v) in parts && continue
        if !isempty(x.group)
            k = (x.group, x.name, x.event, v)
            i = get(at, k, 0)
            i > 0 && (out[i] = x; continue)
            at[k] = length(out) + 1
        end
        push!(out, x)
    end
    out
end

function _curl_json(url)
    out = read(`curl -sS -H "Accept: application/json" $url`, String)
    JSON.parse(out)
end

"""One job of a Buildkite build: `exit` is `nothing` until it has exited, `group`
the label of the group of steps it is in, or `""`, and `soft` a failure the
pipeline says does not count.

One type whether the jobs were fetched or read back from the cache, which
kept them as objects: the two used to be a `NamedTuple` and a `JSON.Object`,
read alike only because both answer `j.state`."""
struct BkJob
    name::String
    state::String
    exit::Union{Nothing,Int}
    id::String
    group::String
    soft::Bool
end
BkJob(name, state, exit, id) = BkJob(name, state, exit, id, "", false)
"A job as the cache kept it. An entry from before `exit` could be null has `\"\"` there."
bk_job(@nospecialize(j)) = BkJob(jstr(j, :name, "?"), jstr(j, :state, "?"), jint(j, :exit),
                                 jstr(j, :id, ""), jstr(j, :group, ""), jbool(j, :soft, false))

"""Every job in a build, but for one that was retried: the job it was retried in
is there too, and is the one that counts.

Uses the build page's own /data/jobs endpoint. `builds/<n>.json` looks like the
obvious choice and is a trap: anonymously it returns build metadata with an
empty jobs array, so job discovery through it silently finds nothing.
"""
function bk_jobs(b; ttl = 300.0)::Vector{BkJob}
    key = string("bkjobs:", bk_key(b))
    hit = cache_get(key, ttl)
    hit === nothing || return BkJob[bk_job(j) for j in anylist(hit[1])]
    out = try
        d = _curl_json(bk_url(b) * "/data/jobs")
        BkJob[BkJob(jstr(j, :name, "?"), jstr(j, :state, "?"), jint(j, :exit_status),
                    jstr(j, :id, ""), jstr(j, :group_label, ""), jbool(j, :soft_failed, false))
              for j in jlist(d, :records) if jstr(j, :retried_in_job_uuid) === nothing]
    catch
        BkJob[]
    end
    cache_put(key, [(name = j.name, state = j.state, exit = j.exit, id = j.id,
                     group = j.group, soft = j.soft) for j in out])
    out
end

bk_failed(jobs::Vector{BkJob}) = BkJob[j for j in jobs
                                       if j.state in ("failed", "broken", "timed_out") ||
                                          (j.exit !== nothing && j.exit != 0)]

"""Tail of a job's log.

The payload is HTML: ANSI colour as spans, and a <time> element per line whose
text is a timestamp. Dropping the time elements first matters - stripping tags
blindly glues the timestamp onto the log text.
"""
function bk_log(b, uuid::AbstractString; tail::Int = 300, ttl = 900.0)
    key = string("bklog:", b.org, "/", b.pipeline, "/", b.build, "/", uuid)
    hit = cache_get(key, ttl)
    txt = if hit === nothing
        t = try
            d = _curl_json("https://buildkite.com/organizations/$(b.org)/pipelines/" *
                           "$(b.pipeline)/builds/$(b.build)/jobs/$uuid/log")
            jstr(d, :output, "")
        catch e
            "could not fetch log: " * first(sprint(showerror, e), 120)
        end
        cache_put(key, t)
        t
    else
        v = hit[1]
        v isa AbstractString ? String(v) : ""
    end
    s = replace(txt, r"<time[^>]*>.*?</time>"s => "")
    s = replace(s, r"<[^>]+>" => "")
    s = unescape_html(s)
    lines = split(s, "\n")
    length(lines) <= tail ? String(s) :
        string("… ", length(lines) - tail, " earlier lines omitted …\n",
               join(lines[end-tail+1:end], "\n"))
end
