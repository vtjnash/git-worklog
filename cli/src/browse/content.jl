
# --- content loading -------------------------------------------------------

"""How long an item has to stay selected before anything is asked about it.

Two debounces, not delays, and they answer two questions. Holding `j` down
passes twenty entries, and a request for each would spend the whole point of
the cache on items nobody read. `LOAD_AFTER` is for an item with nothing cached
at all - one the poll just found - and is short, because until it is fetched
the pane is empty and a quarter of a second is the most an empty pane should
cost the reader who did stop. `REFRESH_AFTER` is for a stale entry that went up
from the cache: the reader has something to look at, and a second of it being
on screen is the difference between reading it and going past it.

A cached entry, current or stale, is never held: showing what is already on
disk costs no request, and the feel of the browser is that moving is free.
"""
const LOAD_AFTER = Ref(0.25)
const REFRESH_AFTER = Ref(1.0)

# The keys under which the detail pane's reads are cached, named once so that
# the loader can ask `cache_age` about an entry without fetching it.
thread_key(url::AbstractString) = string("thread:", url)
"The gh answer, by number: what it was at the time, and so on a clock."
diff_key(it::Item) = string("diff:", it.repo, "#", it.number)

"""The heads whose diff the checkout has answered this launch - what
`mode_cached` asks, since the checkout's answer is not cached and "is there
something to show at once" is then "has this been shown": the first `d` on
an item waits out the dwell like a fetch, and every one after is immediate,
which is what git being the cache means for the pane."""
const DIFFED = Set{String}()

"""
    split_details(md) -> Vector{Tuple{Symbol,String,String}}

Break a comment body into prose and `<details>` blocks, in the order they
appear: `(:text, "", prose)` or `(:details, summary, contents)`.

`Markdown.parse` passes HTML straight through, so a codecov report or a pasted
build log arrives as several hundred lines of raw tags sitting in the middle of
the thread - which is the opposite of what the author meant by folding it away.

Scanned rather than matched with a regex, because these nest: a lazy `.*?` run
to the first `</details>` closes the outer block at the inner one's end and
spills the remainder into the prose.

The summary is the block's own: the first `<summary>` before any nested
`<details>`, never a nested block's borrowed - and a `<summary` whose tag runs
into a `<` before any `>` was never closed, so what follows it up to
`</summary>` is the summary. That is how GitHub draws `<summary\n\ntext\n\n
</summary>` (julia#60824): the HTML block ends at the blank line and the
parser's recovery leaves the text in the summary. Read as one tag instead, the
summary ran on to the first `</summary>` of a block nested inside, and the top
half of the comment came out as one header.
"""
function split_details(md::AbstractString)
    OPEN, CLOSE = r"<details\b[^>]*>"i, r"</details\s*>"i
    out = Tuple{Symbol,String,String}[]
    pos = firstindex(md)
    while pos <= lastindex(md)
        m = findnext(OPEN, md, pos)
        m === nothing && break
        k, depth, closing = nextind(md, last(m)), 1, nothing
        while depth > 0
            o = findnext(OPEN, md, k)
            c = findnext(CLOSE, md, k)
            c === nothing && break
            if o !== nothing && first(o) < first(c)
                depth += 1; k = nextind(md, last(o))
            else
                depth -= 1; k = nextind(md, last(c))
                depth == 0 && (closing = c)
            end
        end
        # Unbalanced: leave the rest as prose rather than guessing where it ends.
        closing === nothing && break
        pre = md[pos:prevind(md, first(m))]
        isempty(strip(pre)) || push!(out, (:text, "", String(strip(pre))))
        inner = md[nextind(md, last(m)):prevind(md, first(closing))]
        o = findfirst(OPEN, inner)
        head = o === nothing ? inner : inner[1:prevind(inner, first(o))]
        smy = match(r"<summary\b(?:[^<>]*>)?(.*?)</summary\s*>"is, head)
        summary = smy === nothing ? "details" :
                  strip(unescape_html(replace(smy[1], r"<[^>]+>" => "")))
        summary = replace(String(summary), r"\s+" => " ")
        content = smy === nothing ? inner : replace(inner, smy.match => "")
        push!(out, (:details, isempty(summary) ? "details" : summary,
                    String(strip(content))))
        pos = nextind(md, last(closing))
    end
    tail = pos > lastindex(md) ? "" : md[pos:end]
    isempty(strip(tail)) || push!(out, (:text, "", String(strip(tail))))
    out
end

"""
    split_fences(md) -> Vector{Tuple{Symbol,String,String}}

Break prose apart from fenced code blocks: `(:text, "", prose)` and
`(:code, language, contents)`.

A fenced block is lifted out of the markdown into a node of its own, so a long
log folds, which is what a long log wants to be; drawn without a border or a
background, so a copy pastes as the code and nothing else; and at the pane's
full width, where a code block inside markdown is indented two. It keeps its
language, and is coloured as the same block inside markdown would be (Term,
which drew markdown until TermInput did, drew it as a bordered panel sized to
its longest line, and a pasted 250-column log broke the pane's wrapping).
"""
function split_fences(md::AbstractString)
    out = Tuple{Symbol,String,String}[]
    buf, code = String[], String[]
    lang, opener, fenced = "", "", false
    flushtext!() = begin
        t = strip(join(buf, "\n"))
        isempty(t) || push!(out, (:text, "", String(t)))
        empty!(buf)
    end
    for line in split(md, '\n')
        m = match(r"^\s*(?:```|~~~)\s*([A-Za-z0-9_+-]*)\s*$", line)
        if m !== nothing
            if fenced
                # Flush the prose here rather than at the opening fence, so the
                # segments come out in the order they were written.
                flushtext!()
                push!(out, (:code, lang, join(code, "\n")))
                empty!(code); fenced = false
            else
                lang, opener, fenced = String(something(m[1])), String(line), true
            end
            continue
        end
        fenced ? push!(code, String(line)) : push!(buf, String(line))
    end
    if fenced
        # Never closed, so it was not a fence: give every line back as prose,
        # in one piece rather than as two segments either side of nothing.
        push!(buf, opener); append!(buf, code)
    end
    flushtext!()
    out
end

"How far a `<details>` chain is followed before its contents are left as text."
const MAX_DEPTH = 3

"""Nodes for one body: its prose, then a folded node per `<details>` block.

The block becomes a sibling drawn inset and starting closed, rather than a child
- which is what a five-hundred-line generated table wants to be, and avoids
turning the flat node list into a tree for the one case that needs one.

Every piece of one body sits one level under that body's node, blocks and the
prose between them alike, so the whole comment folds as a unit. Putting the
trailing prose back at the parent's depth reads correctly but folds wrongly:
closing the comment left its own tail on screen as a stray `…`, and the block
after that tail hung off the tail rather than off the comment.
"""
function body_nodes!(ns::Vector{Node}, header, body, url, open::Bool, depth::Int = 0)
    # GitHub writes CRLF, and this is the one place every body passes through -
    # the markdown path normalised it and `split_fences` never did, so a fenced
    # block came out with a carriage return on the end of every line.
    body = replace(String(body), "\r\n" => "\n")
    segs = depth >= MAX_DEPTH ? [(:text, "", String(body))] :
           collect(Iterators.flatten(
               (k === :text ? split_fences(c) : [(k, sm, c)]
                for (k, sm, c) in split_details(body))))
    lead = (!isempty(segs) && segs[1][1] === :text) ? segs[1][3] : ""
    n = Node(row(header), lead, :md, open, depth)
    isempty(url) || (n.meta["url"] = url)
    push!(ns, n)
    for (k, (kind, summary, content)) in enumerate(segs)
        (k == 1 && kind === :text) && continue
        if kind === :details
            body_nodes!(ns, summary, content, url, false, depth + 1)
        elseif kind === :code
            # Its own node, drawn as plain text: it wraps like everything
            # else, and a block with no border cannot have a broken one - but
            # in its language's colours, where it has a highlighter. Folded
            # when it is long enough to be in the way.
            nl = count(==('\n'), content) + 1
            c = Node(string(isempty(summary) ? "code" : summary, "  ",
                            nl, nl == 1 ? " line" : " lines"),
                     content, :plain, nl <= 12, depth + 1)
            isempty(url) || (c.meta["url"] = url)
            c.meta["lang"] = summary
            push!(ns, c)
        else
            # Prose after a block is the comment carrying on, not a thing of its
            # own: a fence in the middle of a paragraph left the rest of the
            # paragraph under a foldable header called `…`. Nested all the same,
            # so folding the comment still takes it with everything else - which
            # is what the header was there for and the only thing it did.
            t = Node("", String(content), :md, true, depth + 1)
            t.meta["bare"] = true
            push!(ns, t)
        end
    end
    ns
end
body_nodes(header, body, url, open::Bool) = body_nodes!(Node[], header, body, url, open)

"""One run of commits with no comment between them, as a node.

Consecutive is what a push is here. GitHub records the push events themselves
and GraphQL will hand them over, but only as part of `timelineItems` - a second
connection on the same node, paged separately from the comments, for a fact that
is already implied by the order: commits nobody said anything between are
commits that arrived together. Two of somebody's pushes a minute apart do read
as one here, and that is the same thing a reader coming back to the thread
cares about anyway.

Folded past three, with the newest headline as the peek: a rebase of forty
commits is context for the comment under it rather than forty lines to scroll.
"""
function push_node(@nospecialize(run), url::AbstractString)
    cs = anylist(run)
    n = length(cs)
    at = jstr(cs[end], :at, "")
    when = when_str(at)
    # The last commit's author, which is whose push it was except where a run
    # collected two people's. A list of names on the header would be a byline
    # about the push rather than about a person, which is not what a byline is.
    by = jstr(cs[end], :by, "")
    who = isempty(by) ? "" : string(by, "  ")
    peek = strip(first(replace(jstr(cs[end], :headline, ""), r"\s+" => " "), 58))
    body = join((string(first(jstr(c, :oid, ""), 8), "  ", when_str(jstr(c, :at, "")), "  ",
                        oneline(jstr(c, :headline, ""))) for c in Iterators.reverse(cs)), "\n")
    hd = faced(string("↑ pushed ", n, n == 1 ? " commit" : " commits"), THEME.settled) *
         "  " * faced(string(who, when), THEME.dim)
    nd = Node(hd * "   " * peek, body, :plain, n <= 3)
    nd.meta["byline"] = hd
    nd.meta["src"] = string("pushed ", n, n == 1 ? " commit" : " commits",
                            "  ", who, when)
    # The branch's own page, since a push is not a comment and has no anchor in
    # the thread to point at.
    nd.meta["url"] = string(url, "/commits")
    nd.meta["push"] = n
    # The whole sha behind each row of the body, in the order drawn: the rows
    # show eight characters, and `o` on one opens that commit.
    nd.meta["oids"] = String[jstr(c, :oid, "") for c in Iterators.reverse(cs)]
    nd.meta["at"] = at
    nd
end

"""One change of state, as a node: closed, merged, reopened, converted to
draft, ready for review.

A header and no body, like the rule below: what happened, who did it and when,
and what else the event says - what closed it (`by julia#63266`, a commit) and
why (`not planned`), where a merge went (`into master  fd4b58c`). It is in the
activity list because it is activity: "they replied, then it was merged" is
one sequence, and a thread that ended at the last comment read as open a day
after the merge. Merged is `merged` and closed is `closed`, the colours the state
has on the pane's header; reopened is waiting, since it is open work again.

Followed to the closer when there is one - the pull request that fixed it is
where the answer is - and to the item itself otherwise.
"""
function state_node(@nospecialize(e), url::AbstractString)
    kind = jstr(e, :kind, "")
    (col, word) = kind == "merged" ? (THEME.merged, "\u2713 merged") :
                  kind == "closed" ? (THEME.closed, "\u2717 closed") :
                  kind == "reopened" ? (THEME.waiting, "\u21bb reopened") :
                  kind == "draft" ? (THEME.dim, "converted to draft") :
                                    (THEME.settled, "ready for review")
    by = jstr(e, :by, "")
    at = jstr(e, :at, "")
    when = when_str(at)
    closer = jstr(e, :closer, "")
    reason = jstr(e, :reason, "")
    into = jstr(e, :into, "")
    oid = jstr(e, :oid, "")
    said = kind == "closed" ? join(filter(!isempty, [isempty(closer) ? "" : string("by ", closer),
                                                     isempty(reason) ? "" : string("as ", reason)]),
                                   ", ") :
           kind == "merged" ? join(filter(!isempty, [isempty(into) ? "" : string("into ", into), oid]),
                                   "  ") : ""
    # No `byline`: an open header is drawn as its byline in place of the peek,
    # and there is no body under this one for the rest to be read off - so the
    # whole of it stays on the header.
    nd = Node(faced(word, col) * "  " *
              faced(string(isempty(by) ? "" : string(by, "  "), when), THEME.dim) *
              (isempty(said) ? "" : string("   ", said)), "", :plain, true)
    nd.meta["src"] = string(word, "  ", isempty(by) ? "" : string(by, "  "), when,
                            isempty(said) ? "" : string("  ", said))
    nd.meta["url"] = jstr(e, :closer_url, url)
    nd.meta["at"] = at
    nd
end

"""A submitted review, as nodes: the verdict, who and when on the header, and
its words under it the way a comment's are - or nothing under it, for the
approval that says nothing else, which is a header like a state change.

Approved is settled and changes requested blocked, the colours the verdict has
on the row; a comment review is plain, since it is a comment; a dismissed one
is dim - GitHub keeps no record of what it had said.
"""
function review_node(@nospecialize(e), url::AbstractString)
    state = jstr(e, :state, "")
    (col, word) = state == "approved" ? (THEME.settled, "\u2713 approved") :
                  state == "changes_requested" ? (THEME.blocked, "\u2717 changes requested") :
                  state == "dismissed" ? (THEME.dim, "review dismissed") :
                                         (Face(), "reviewed")
    by = jstr(e, :by, "")
    who = isempty(by) ? "" : string(by, "  ")
    when = when_str(jstr(e, :at, ""))
    hd = faced(word, col) * "  " * faced(string(who, when), THEME.dim)
    txt = strip(jstr(e, :body, ""))
    link = jstr(e, :url, "")
    link = isempty(link) ? String(url) : link
    ns = isempty(txt) ? [Node(hd, "", :plain, true)] : body_nodes(hd, txt, link, true)
    if !isempty(txt)
        lead = isempty(strip(ns[1].raw)) && length(ns) > 1 ? String(ns[2].header) : ns[1].raw
        ns[1].header = hd * "   " * strip(first(replace(lead, r"\s+" => " "), 58))
        ns[1].meta["byline"] = hd
    end
    ns[1].meta["src"] = string(word, "  ", who, when)
    ns[1].meta["url"] = link
    ns[1].meta["at"] = jstr(e, :at, "")
    ns
end

"""The rule the new part of a thread begins under.

Drawn from the done stamp alone, which is the whole of what it needs: `e` marks
the thread done up to the moment it was *fetched*, so everything written before
that stamp was on screen and everything written after it was not. There is no
second record of where you had got to, because a second record is a second
answer that can disagree with this one.

It is a node rather than a decoration so that `n`/`N` reaches it, folding above
it works, and `collect_pending!` has something to open the pane on.
"""
function newmark_node(n::Int; why::AbstractString = "you last looked",
                      face::Face = THEME.waiting)
    nd = Node(faced(string("new since ", why), face) * "  " *
              faced(string(n, n == 1 ? " entry" : " entries"), THEME.dim),
              "", :plain, true)
    nd.meta["newmark"] = true
    nd.meta["src"] = string("--- new since ", why, " ---")
    nd
end

"""
    thread_rules(it) -> (read, snoozed)

The two stamps a thread draws a rule under: where you last looked, and where
the last snooze put it to sleep - each `nothing` for no rule.

The first is the done stamp, `done_upto`, except where the stamp is the
snooze's own or the wake has since said unread with none: a snooze stamps the
seen bit to put the row away, and was the rule's place until it woke and took
the stamp with it, which left a thread that had moved under its snooze with no
rule at all. There it is the stamp the snooze wrote over, `snooze_read`, the
floor for none. The second is the snooze's stamp, `snooze_done`, while it is
newer than the first - a look since the snooze is past it and says it all.
"""
function thread_rules(it::Item)
    upto = done_upto(it)
    sn = get_field(it.url, "snooze_done")
    (sn === nothing || !truthy(sn)) && return (upto, nothing)
    if upto === nothing || upto == sn
        v = get_field(it.url, "snooze_read")
        upto = v === nothing ? floor_of(it, source_since()) : truthy(v) ? String(v) : nothing
    end
    (upto, upto === nothing || sn > upto ? String(sn) : nothing)
end

"""The last node of a stale thread opened from the cache: the re-read is coming,
and what it brings lands here, below the newest thing shown. The border says
`reloading …` too, but only once the re-read starts, a second after the thread
went up, and away in the margin; this is where the eye is when it looks for
the new part. Added where a thread lands (`collect_pending!`); the re-read
replaces it with the thread as it is, and one that fails takes it away."""
function refreshing_node()
    nd = Node(faced("refreshing \u2026", THEME.dim), "", :plain, true)
    nd.meta["refreshing"] = true
    nd.meta["src"] = "refreshing \u2026"
    nd
end

isrefreshing(n::Node) = get(n.meta, "refreshing", false) === true

"""One entry of the activity list: what it is, when, and the record it came from
- a comment, a review or a state change as read, or for a push the run of
commits. `c` stays untyped, as its readers are (`activity_list`); `kind` and
`at` are what every one of them branches and sorts on, and are typed so that
none of those is a dynamic call."""
const ActivityEntry = @NamedTuple{kind::Symbol, at::String, c::Any}

"""Consecutive pushes folded into one entry, keeping everything else in place.

The run is stamped at its *last* commit, so a push that is half older than the
done mark still lands wholly below the rule. That is the safe direction: it
shows a commit you had already seen among the new ones, where the other way
round hides one you have not.
"""
function group_pushes(evs)
    out = ActivityEntry[]
    for e in evs
        if e.kind === :push && !isempty(out) && out[end].kind === :push
            run = push!(out[end].c, e.c)
            out[end] = (kind = :push, at = e.at, c = run)
        else
            push!(out, e.kind === :push ? (kind = :push, at = e.at, c = Any[e.c]) : e)
        end
    end
    out
end

"""The activity list: comments, pushes and state changes in the order they
happened, which is one sequence and was being read as two. "They replied,
then pushed, then replied" is the shape of most review conversations, and
the pushes were a field on the item while the replies were the pane.

A review is a comment for this purpose: it is said in the thread and sorts
among the comments. It is cut where they are and nowhere else - by
`Events.thread_window`, which knows whether any were - so a review from
before the first comment of a thread shown whole is the first thing said.

Only the pushes that fall inside the window the comments are shown for - the
thread is the last thirty of those - so a branch with two hundred commits
does not arrive above the first thing anybody said. The state changes are
all shown, wherever they fall: there are a handful at most, and a close from
before the window is the one thing a reader of the last thirty comments most
needs told.

A commit and a comment stamped the same second: the commit first, because
the reply is about the push in that case and never the other way round. A
comment and a close the same second: the comment first, since "closing as
fixed by #N" is what the close button with a comment produces, in that
order. Consecutive pushes are one entry ([`group_pushes`](@ref)).

Each entry is `(kind, at, c)`: `:comment` with the comment, `:push` with the
run of commits, `:state` with the event, `:review` with the review. What the browser draws and what
`wl show` and `wl thread` print, so the three agree on what happened.

**Not specialized**, nor are the node builders under it: a list can be typed
by what is in it - a fetch's, and every one under JSON3, where `[]` was
`JSON3.Array{Union{}}` - and a thread's three lists are empty or not
independently, so each mix was a compilation of its own; the precompile trace
had this one several times over. The rows are read by `get` either way.
"""
function activity_list(@nospecialize(cs), @nospecialize(cms), @nospecialize(sts))
    cs_ = anylist(cs)
    from = isempty(cs_) ? "" : jstr(first(cs_), :created_at, "")
    evs = ActivityEntry[]
    for c in cs_
        push!(evs, (kind = :comment, at = jstr(c, :created_at, ""), c = c))
    end
    for c in anylist(cms)
        t = jstr(c, :at, "")
        (isempty(from) || t >= from) && push!(evs, (kind = :push, at = t, c = c))
    end
    for e in anylist(sts)
        t = jstr(e, :at, "")
        push!(evs, (kind = jstr(e, :kind, "") == "review" ? :review : :state, at = t, c = e))
    end
    sort!(evs; by = e -> (e.at, e.kind === :push ? 0 : e.kind === :state ? 2 : 1))
    group_pushes(evs)
end

"""Who an activity entry is by: the commenter, the reviewer, whoever changed
the state, and for a run of pushes its last commit's author."""
entry_by(e) = e.kind === :comment ? jstr(jobj(e.c, :user), :login, "") :
              e.kind === :push ? jstr(last(anylist(e.c)), :by, "") : jstr(e.c, :by, "")

"""The thread pane of an adopted branch, which has no thread.

Nothing about it is on GitHub, so there is nothing to ask for - and asking,
which is what happened, was a `local:` url split as if it were a GitHub one.
What it has instead is the note, the one thing written about it, so that is the
body; a branch without one says how to write it.
"""
function local_nodes(it::Item)
    lead = Node(string("local branch ", it.branch, " - no thread"),
                string("This is an adopted branch of ", it.repo,
                       ". No pull request of it is on GitHub, so there is no ",
                       "thread to read, here or anywhere, until it is pushed and ",
                       "opened as one",
                       isempty(it.web) ? "" : string(" - which is done from ", it.web),
                       ". Its title is the tip's subject, and the note below is ",
                       "yours: `v` writes it."),
                :md, true)
    isempty(it.web) || (lead.meta["url"] = it.web)
    ns = Node[lead]
    isempty(it.note) ? push!(ns, Node("no note - `v` writes one", "", :plain, true)) :
                       body_nodes!(ns, "your note", it.note, "", true)
    ns
end

"""The commit a `Commit` notice is about, as `(repo, sha)` - off the block's
link, which `notice_web` builds as `/commit/<sha>`, with `#commitcomment-<id>`
on the end when the thread named a comment - or `nothing` for a block whose
link is not a commit's. The link is the block's one fact that carries the
sha, so a block written before the comments were read here reads them too."""
function notice_commit(it::Item)
    (it.notice == "Commit" && !isempty(it.repo)) || return nothing
    m = match(r"/commit/([0-9a-f]+)(?:#commitcomment-\d+)?$", it.web)
    m === nothing ? nothing : (it.repo, String(something(m[1])))
end

"""How a notice's comments are read: the REST path, answered as `api_get`
answers it - the list, whole. A hook, so the suite can answer instead.

The suite answers in its place and so never runs this line, and a wrong
line here is wrong in the real window alone: `[1]` on the end, left from
when the path named one comment, handed the first comment where the list
was wanted, and every commit notice read as `not a list` (2026-10-22)."""
const NOTICE_READ = Ref{Any}(path -> Events.api_get(path))

"""A notice's own facts: what it is, why GitHub said so, where, when, and
the link - and, under them, the comments on the commit a commit notice is
about, which are what the daily jobs say and the one thing worth a request.
A release's notes are not read yet; `o` opens the page, and `y` copies the
link.

**The commit's whole list, not the one comment the thread names.** The
thread's `latest_comment_url` is the last comment as of the notification,
and a pane that read that one showed a conversation on a commit - seven
comments on one of 2026-10-13, four of them a reply and its answers - as its
last line alone. So the ask is `/commits/<sha>/comments`, oldest first as
GitHub lists them, one page of a hundred: a commit with more is not a
notice's business. One `GET`, kept under the thread's key with the thread's
window, so a notice looked at twice costs one request and `R` reads it
again; a read that fails leaves the facts standing, with the failure under
them. Each is drawn as a thread's comment is (`push_comment!`), and not to
be replied to: a commit comment has no review thread. A cached copy from
before this, one comment rather than a list, is read over.

The time is the header's, as a comment's is - `meta["at"]`, and how long
ago drawn per frame - and never in the body: a date written there with its
age was the age as of the load, and its escapes were markdown's to mangle."""
function notice_nodes(it::Item, at::DateTime; fresh::Bool = false)
    cc = notice_commit(it)
    lead = Node(string(notice_word(it.notice), "  ", when_str(it.moved_at), "  ", it.title),
                string("GitHub notified you of this ", isempty(it.notice) ? "notification" :
                       type_words(it.notice), " in ", isempty(it.repo) ? "a repository" : it.repo,
                       isempty(it.reason) ? "" :
                       string(" (", replace(it.reason, "_" => " "), ")"),
                       ". It is neither an issue nor a pull request, and so has no thread",
                       cc === nothing ? "" : " - the commit's comments are below, and `R` reads them again",
                       ". `o` opens it on GitHub",
                       isempty(it.web) ? "" : string(", at ", it.web),
                       ". `e` or `x` dismisses it, and dismissed it stays until GitHub ",
                       "notifies you of it again."),
                :md, true)
    lead.meta["at"] = it.moved_at
    isempty(it.web) || (lead.meta["url"] = it.web)
    ns = Node[lead]
    cc === nothing && return ns
    c = try
        key = thread_key(it.url)
        hit = fresh ? nothing : cache_get(key, CACHE_FRESH[]; keep_s = CACHE_KEEP[])
        if hit === nothing || !(hit[1] isa AbstractVector)
            got = NOTICE_READ[](string("/repos/", cc[1], "/commits/", cc[2], "/comments?per_page=100"))
            cache_put(key, got)
            got
        else
            hit[1]
        end
    catch e
        push!(ns, failednode("could not read the comments", first(sprint(showerror, e), 200)))
        return ns
    end
    c isa AbstractVector || (push!(ns, failednode("could not read the comments",
                                                  "GitHub answered with something that is not a list"));
                             return ns)
    isempty(c) && push!(ns, Node("no comments on the commit", "", :plain, true))
    for cm in c
        cm isa AbstractDict || continue
        push_comment!(ns, cm, jstr(cm, :created_at, it.moved_at), it.web, login(); reply = false)
    end
    ns
end

"""One comment's nodes, onto `ns`, as every comment in a thread is drawn -
and a commit comment under its notice: who and when with a peek on the
header, the body under it, folded blocks and all (`body_nodes`), and the
line it was left on where it was left on one.

A comment in a resolved thread says `[resolved]` before the name, on the
header open or closed, and is not folded for it: the list is what was said in
order, and the mark is which of it no longer waits for an answer.

`url` is where the comment is when it carries no `html_url` of its own.
`reply` says `c` may answer it in its thread: only a review comment has one,
so an issue comment leaves it off and `c` there writes a new comment, and a
commit comment, which has no thread at all, is given `false`."""
function push_comment!(ns::Vector{Node}, c, at::AbstractString, url::AbstractString,
                       me::AbstractString; reply::Bool = true)
    who = jstr(jobj(c, :user), :login, "?")
    when = when_str(at)
    txt = strip(jstr(c, :body, ""))
    # Anchored, so following it lands on this comment rather than the top.
    url = jstr(c, :html_url, url)
    # A review comment reads as a non-sequitur in a chronological list
    # without the line it was left on. The diff pane places it against the
    # code; here it at least says where it was pointing.
    loc = comment_loc(c)
    made = body_nodes(string(who, "  ", when), txt, url, true)
    # The peek belongs to the prose. A comment that is nothing but a folded
    # block has none, so it borrows the summary - "<details><summary>" is
    # not a useful thing to read on the header line.
    lead = isempty(strip(made[1].raw)) && length(made) > 1 ?
           String(made[2].header) : made[1].raw
    peek = strip(first(replace(lead, r"\s+" => " "), 58))
    res = jbool(c, :resolved, false)
    mark = res ? faced("[resolved]", THEME.dim) * " " : row("")
    made[1].header = mark * who * "  " * when * loc * "   " * peek
    # The header's peek is cut mid-word; copy the byline instead, since the
    # body itself is on the rows underneath it. `byline` is the same thing
    # for the screen rather than for the clipboard, so it keeps the colour
    # on the location - it is what the header reads as once the node is open
    # and the peek would be repeating the row below it.
    made[1].meta["src"] = string(res ? "[resolved] " : "", who, "  ", when, String(loc))
    made[1].meta["byline"] = mark * who * "  " * when * loc
    # The time itself, for `rows` to say how long ago that was against
    # the frame's clock; the header carries only the date.
    made[1].meta["at"] = String(at)
    made[1].meta["mine"] = !isempty(me) && who == me
    # Only a review comment can be replied to in a thread; an issue comment
    # has no thread to reply into, so `c` there writes a new one.
    (reply && !isempty(loc)) && (made[1].meta["comment_id"] = jget(c, :id))
    append!(ns, made)
end

"""Read the thread from GitHub and put it in the cache under `thread_key`, the
shape `comment_nodes` reads back. Its own function so the prefetch fills the
very entry the pane will look for."""
function fetch_thread!(url::AbstractString)
    body, cs, cms, sts, lines = Events.thread(url; limit = 30)
    cache_put(thread_key(url), (body = body, comments = cs, commits = cms, events = sts,
                                lines = lines))
    (body, cs, cms, sts, lines)
end

function comment_nodes(it::Item, at::DateTime; fresh::Bool = false)
    islocal(it) && return local_nodes(it)
    isnotice(it) && return notice_nodes(it, at; fresh)
    local body, cs, cms, sts, lines
    stale = false
    asof = nothing          # when a cached copy was read; `loadedat`
    try
        key = thread_key(it.url)
        hit = fresh ? nothing : cache_get(key, CACHE_FRESH[]; keep_s = CACHE_KEEP[])
        if hit === nothing
            body, cs, cms, sts, lines = fetch_thread!(it.url)
        else
            # Read by kind, so a damaged entry is an empty thread rather than
            # a `MethodError` in whichever reader meets it first.
            v = hit[1]
            body, cs = jobj(v, :body), jlist(v, :comments)
            # Absent on an entry written before the pushes, and then the state
            # events, were drawn in here. A thread kept for a week is worth
            # showing without them rather than dropped for want of a field
            # that is new.
            cms, sts = jlist(v, :commits), jlist(v, :events)
            lines = jobj(v, :lines)
            stale = hit[2] > CACHE_FRESH[]
            asof = time() - hit[2]
        end
    catch e
        return [failednode("could not load thread", first(sprint(showerror, e), 200))]
    end
    ns = Node[]
    who0 = jstr(jobj(body, :user), :login, "?")
    btxt = strip(jstr(body, :body, ""))
    if !isempty(btxt)
        body_nodes!(ns, string(who0, " opened this"), btxt,
                    jstr(body, :html_url, it.url), true)
        ns[1].meta["at"] = jstr(body, :created_at, "")
    end
    # Whose each box is, for `header_bg`: present on a comment or a review and
    # on nothing else, which is what says it is a box at all.
    me = login()
    isempty(ns) || (ns[1].meta["mine"] = !isempty(me) && who0 == me)
    evs = activity_list(cs, cms, sts)
    # Where the new part starts, and how much of it there is. Nothing at all for
    # an item never marked done: the whole thread is new then, and a rule above
    # the first line of it says nothing. It starts at somebody else's entry,
    # the same rule the wake table keeps: your own reply, push or review after
    # the stamp is not news to you, and a rule over it alone said there was some.
    # The stamp or the floor, as the list reads it: the stamp alone left no rule
    # on a row read by construction, which the list called unread all the same.
    # And a second rule where a snooze put it away, when that is later than
    # the last look: what moved while it slept (`thread_rules`).
    upto, snoozed = thread_rules(it)
    # And nothing for a thread opened since, by somebody else: the floor is
    # older than all of it, the opening post included, which is drawn first
    # and is no entry for the rule to go above. Under it the rule stood over
    # the first push - its commits dated before the opening, so older than
    # the post above it (libuv#5295). Bound once, for the closure below.
    opened = jstr(body, :created_at, "")
    seen = upto !== nothing && opened > upto && (isempty(me) || who0 != me) ? nothing : upto
    mk = seen === nothing ? nothing :
         findfirst(e -> e.at > seen && (isempty(me) || entry_by(e) != me), evs)
    mark = mk === nothing ? 0 : mk
    # The snooze's rule, from its own stamp, never above the look's - and one
    # rule where the two fall on the same entry, saying both.
    smk = snoozed === nothing || (opened > snoozed && (isempty(me) || who0 != me)) ? nothing :
          findfirst(e -> e.at > snoozed && (isempty(me) || entry_by(e) != me), evs)
    smark = smk === nothing ? 0 : smk
    for (k, e) in enumerate(evs)
        if k == mark
            push!(ns, newmark_node(length(evs) - mark + 1;
                                   why = k == smark ? "you last looked, and the snooze" :
                                                      "you last looked"))
        elseif k == smark
            push!(ns, newmark_node(length(evs) - smark + 1; why = "the snooze",
                                   face = THEME.accent))
        end
        if e.kind === :push
            push!(ns, push_node(e.c, it.url))
            continue
        elseif e.kind === :state
            push!(ns, state_node(e.c, it.url))
            continue
        elseif e.kind === :review
            rn = review_node(e.c, it.url)
            rn[1].meta["mine"] = !isempty(me) && entry_by(e) == me
            append!(ns, rn)
            continue
        end
        push_comment!(ns, e.c, e.at, it.url, me)    # `e.at` is its `created_at`
    end
    # **What this thread shows you up to**, which is what `e` marks the item
    # seen up to: the newest event on screen - a comment, a review or a review
    # comment, a push, a close or a merge, the body's own last edit - and no clock at
    # all, this machine's or GitHub's. A comment that landed while the reads
    # were in flight is either here, and seen, or not here, and newer than
    # this - unread at the next refresh, as it should be. A cached thread
    # stamps the same, since the newest thing in it is the newest thing in
    # it. `e` takes the max of this and `moved_at`, for the movements a
    # thread does not show: a CI edge, a review request.
    newest = thread_seen(body, cs, cms, sts)
    isempty(ns) || isempty(newest) || (ns[1].meta["seen_up_to"] = newest)
    out = isempty(ns) ? [Node("no comments", "", :plain, true)] : ns
    stale && (out[1].meta["stale"] = true)
    asof === nothing || (out[1].meta["asof"] = asof)
    # How big the whole change is, for the pane's border (`diff_size`).
    adds, dels = jint(lines, :additions), jint(lines, :deletions)
    adds === nothing || dels === nothing || (out[1].meta["lines"] = (adds, dels))
    # For `collect_pending!` to latch onto the item; see `latch_mention!`.
    why = thread_mention(body, cs, login())
    isempty(why) || (out[1].meta["mentioned"] = why)
    out
end

"""The newest time anywhere in a thread as read: the comments, the pushes,
the state changes and reviews, and the opening post's last edit; `""` for
none. Its own function, not specialized, and loops rather than a flattened
generator: a list can be typed by what is in it, and a generator over one
is a type of its own whatever the argument says - so every mix of empty and
not was a `maximum` compiled again. See `activity_list`."""
function thread_seen(@nospecialize(body), @nospecialize(cs), @nospecialize(cms), @nospecialize(sts))
    seen = jstr(body, :updated_at, "")
    for c in anylist(cs)
        seen = max(seen, jstr(c, :created_at, ""))
    end
    for c in anylist(cms)
        seen = max(seen, jstr(c, :at, ""))
    end
    for e in anylist(sts)
        seen = max(seen, jstr(e, :at, ""))
    end
    seen
end

"""Does `txt` name `me` - an `@me` GitHub would link? Not inside code, fenced
or inline, and not the tail of an address or another name (`a@me`, `@me-x`)."""
function names_you(txt::AbstractString, me::AbstractString)
    isempty(me) && return false
    t = replace(txt, r"```.*?(```|\z)"s => " ", r"`[^`\n]*`" => " ")
    occursin(Regex(string("(?<![\\w@/.`-])@", "\\Q", me, "\\E", "(?![\\w-])"), "i"), t)
end

"""The first place in a thread somebody other than you wrote `@you`, as the
sentence `mentioned` carries, or `""`. The opening post first, then the
comments in the order they came; only what was loaded, which is the newest
thirty. Your own team is not looked for: which teams you are in is not a thing
this program knows."""
function thread_mention(@nospecialize(body), @nospecialize(cs), me::AbstractString)
    why = mention_by(body, me)
    for c in cs
        isempty(why) || break
        why = mention_by(c, me)
    end
    why
end

# One post of `thread_mention`'s, and not a flattened iterator over the opening
# post and the comments: that is a type per shape of `cs` (see `thread_seen`).
function mention_by(@nospecialize(c), me::AbstractString)
    who = jstr(jobj(c, :user), :login, "")
    lowercase(who) == lowercase(me) && return ""
    names_you(jstr(c, :body, ""), me) || return ""
    when = first(jstr(c, :created_at, ""), 10)
    string("@", me, " by ", isempty(who) ? "?" : who, isempty(when) ? "" : string(", ", when))
end

"""The pull request's diff as GitHub answers it, or a `FetchError`.

The pull request asked for as `application/vnd.github.diff`, which is what
`gh pr diff` asked for too. `run(path)` answers as `github` does, and its
reason is a failed node's, never a row printed onto the frame. A diff that
carries a terminal escape sequence comes back verbatim - gh refused to write
one to a pipe - and `inert` in `hunk_nodes` is what keeps it off the terminal.
"""
function fetch_diff(it::Item; run = diff_run)
    rc, out, err = run(string("/repos/", it.repo, "/pulls/", it.number))
    rc == 0 || throw(FetchError(first(strip(isempty(err) ? out : err), 300)))
    out
end

diff_run(path::AbstractString) =
    retrying(() -> github("GET", path; accept = "application/vnd.github.diff"))[1:3]

"""One node per hunk, not per file.

A file-sized node makes n/N step over whole files, which is the wrong grain for
reading a change: hunks are the units you actually move between. The file name
stays in each hunk's header so the context is never lost.

**The checkout answers first, gh second.** Both ends of the diff are known -
the head from the lanes, the base branch and where it was on the item - and
a pinned checkout has the objects, or fetches them once as `p` and `]`
already do. So the diff is [`pr_diff`](@ref), computed every time: `git
diff` between two shas is milliseconds and never stale, where `gh pr diff`
by number was cached for two minutes whatever was pushed inside them, and a
request every two minutes past that whether anything moved or not. gh's
answer, under its key and its clock, is for an item with no checkout
pinned, a head the checkout cannot get, or a base it cannot bring up to
date - and for the `stale` flag, which a local answer has no use for.
"""
function diff_nodes(it::Item; fresh::Bool = false, run = diff_run)
    islocal(it) && return local_diff_nodes(it)
    # Issues have no diff, and asking gh for one fails with a GraphQL error
    # rather than an empty result. The assigned lane is full of them.
    it.is_pr || return [Node(string("no diff - this is ", not_pr(it)), "", :plain, true)]
    stale = false
    asof = nothing
    # The commit the hunks are numbered against, for a comment to be pinned
    # to: the head the checkout diffed to, and unknown for gh's copy, which
    # is at the head now for as long as it is fresh - as GitHub's default is.
    at_head = ""
    repo = nothing
    txt = try
        repo = repo_path(it.repo)
        # `head_sha` asks GitHub for a head the lanes did not supply, which is
        # worth it only where a checkout could use the answer.
        head = repo === nothing ? it.head : head_sha(it)
        local_ = repo === nothing || isempty(head) ? nothing :
                 pr_diff(repo, it.repo, it.number, it.base, it.base_sha, head)
        if local_ !== nothing
            push!(DIFFED, string(it.url, "@", head))
            at_head = head
            local_
        else
            key = diff_key(it)
            hit = fresh ? nothing : cache_get(key, CACHE_FRESH[]; keep_s = CACHE_KEEP[])
            if hit === nothing
                d = fetch_diff(it; run = run)
                cache_put(key, d)
                d
            else
                stale = hit[2] > CACHE_FRESH[]
                asof = time() - hit[2]
                v = hit[1]
                v isa AbstractString ? String(v)::String : ""
            end
        end
    catch e
        return [failednode("no diff (not a PR, or GitHub failed)",
                           first(sprint(showerror, e), 200))]
    end
    ns = hunk_nodes(txt, string(it.url, "/files"); head = at_head)
    isempty(ns) && (ns = [Node("empty diff", "", :plain, true)])
    cn = isempty(at_head) ? nothing : whole_commit_node(it, repo, at_head)
    cn === nothing || pushfirst!(ns, cn)
    # Before two requests for the comments, which a reader who has gone on
    # to the next item does not need answered.
    checkpoint()
    out = place_comments(ns, it)
    stale && !isempty(out) && (out[1].meta["stale"] = true)
    asof === nothing || isempty(out) || (out[1].meta["asof"] = asof)
    out
end

"""The message of the one commit a diff is, as the node at its top: the
subject on the header with its sha, author and time, the rest of the message
under it, open - a diff that is one commit is read with what its author said
it was for, and `d d` and `p` draw it with no thread beside it to say.
`nothing` where the diff is more than one commit, or the checkout has not got
it. From the checkout alone, which is where a diff of one commit comes from
in the first place; gh's copy by number is the whole pull request and is not
asked which commits it is. `o` on it opens the commit (`commit_target`); the
`#123`s in it are links to the repository (`autolink`), as a thread's are.
"""
function commit_node(it::Item, repo, sha::AbstractString)
    m = commit_message(repo, sha)
    m === nothing && return nothing
    subj, body, by, at = m
    subj = first(inert(subj))
    when = when_str(at)
    said = join(filter(!isempty, [by, when]), "  ")
    n = Node(faced(first(sha, 8), THEME.dim) * "  " * subj *
             (isempty(said) ? row("") : "  " * faced(said, THEME.dim)),
             first(inert(body)), :plain, true)
    n.meta["sha"] = String(sha)
    n.meta["src"] = string(first(sha, 8), "  ", subj)
    n.meta["repo"] = it.repo
    n.meta["url"] = islocal(it) ? weblink(it) :
                    string("https://github.com/", it.repo, "/commit/", sha)
    n
end

"""`commit_node` for the whole of a pull request or branch: its one commit,
or `nothing` where it has more - counted as the picker counts them
(`pr_commits`), from the merge base `pr_diff` measured from."""
function whole_commit_node(it::Item, repo, head::AbstractString)
    cs = pr_commits(repo, it.repo, it.base, it.base_sha, head)
    cs === nothing || length(cs) != 1 ? nothing : commit_node(it, repo, cs[1][1])
end

"""An adopted branch's `d`: its checkout's diff from where it leaves the
default branch (`branch_diff`), which is the diff a pull request opened from
it would show. The checkout alone - there is no copy of it on GitHub to ask
for - so every way that has nothing is said, and no comments are placed,
since none can have been left."""
function local_diff_nodes(it::Item)
    repo = repo_path(it.repo)
    repo === nothing &&
        return [Node(string("no checkout pinned for ", it.repo), "", :plain, true)]
    head = local_head(it)
    isempty(head) &&
        return [Node(string("no branch ", it.branch, " in ", repo), "", :plain, true)]
    isempty(it.base) &&
        return [Node(string("no default branch found in ", repo, " to diff against"),
                     "", :plain, true)]
    txt = branch_diff(repo, it.repo, it.base, head)
    if txt === :missing
        rem = remote_for(repo, it.repo)
        return [failednode(string(rem, " has no branch ", it.base),
                           string("`", it.base, "` is what a branch of `", it.repo,
                                  "` is measured against: the default branch GitHub " *
                                  "names, once a pull request of the repository has " *
                                  "been looked at, and until then what `", rem,
                                  "/HEAD` in the checkout names - which `git clone` " *
                                  "sets and nothing after moves, so a remote whose url " *
                                  "was changed keeps naming a branch of the repository " *
                                  "it used to be.\n\n`git -C ", repo, " remote set-head ",
                                  rem, " -a` repairs that."))]
    end
    txt === nothing &&
        return [failednode(string("could not diff ", it.branch, " against ", it.base),
                           string("The checkout has no copy of `", it.base,
                                  "`, or none that shares history with `",
                                  first(head, 8), "`."))]
    push!(DIFFED, string(it.url, "@", head))
    ns = hunk_nodes(txt, weblink(it); head = head)
    isempty(ns) && (ns = [Node(string("no change from ", it.base), "", :plain, true)])
    cn = whole_commit_node(it, repo, head)
    cn === nothing || pushfirst!(ns, cn)
    ns
end

"""Has this item a diff for `d` and `p` to show: a pull request, or a branch
adopted into being an item, whose checkout answers for it."""
has_diff(it::Item) = it.is_pr || islocal(it)

"What `d`'s picker calls all of an item's change."
whole_word(it::Item) = islocal(it) ? "branch" : "pull request"

"""Unified diff text as one node per hunk, carrying the ranges that `[`/`]` and
`place_comments` measure against, and `head`, the commit the new side is
numbered against, for `add_review_thread` to pin a comment to - empty when
the text came from gh and the commit is not known.

Its own function because there are two diffs in this program now: the pull
request's whole change, and what has been pushed to it since you last looked.
They differ in where the text comes from and in nothing else, and a second
parser would be a second set of hunk ranges to keep in step with `hunk_line_at`.

A file git saw renamed or copied keeps both names: `file` is the new one,
which is what the checkout and GitHub's comments know it by, and `oldfile`
the one it had, said on the header as `git diff --stat` says it
(`rename_name`). A rename with no hunk under it - the file moved whole - is
a header alone (`rename_node`), since the move is the only thing the diff
has to say about it and it was said nowhere. And once every hunk is read, a
block of lines taken out of one place and put down the same in another,
anywhere in the diff, is marked moved (`mark_moved!`): that is a fact about
the whole diff, not about the hunk, so it is found here and not at the draw.
"""
function hunk_nodes(txt::AbstractString, url::AbstractString; head::AbstractString = "")
    txt, ctl = inert(txt)
    ns, file, buf, inhunk = Node[], "", String[], false
    # Whether the file is one the change creates, and the name it had if git
    # saw it renamed or copied: said between `diff --git` and its first `@@`,
    # and nowhere after.
    newfile, oldfile, copied, hunks = false, "", false, 0
    pending_range, pending_old, pending_func = (0, 0), (0, 0), ""
    # Each hunk goes to `hunk_node` whole when the next begins, not to a
    # `flush!` closure: all of these are assigned again, and a closure over
    # them would box every one.
    for l in split(txt, "\n")
        checkpoint()            # a turn for the keys, and a stop if they left
        if startswith(l, "diff --git")
            inhunk && push!(ns, hunk_node(file, buf, pending_range, pending_old, pending_func,
                                          url, head, newfile, oldfile))
            inhunk || hunks > 0 || isempty(oldfile) ||
                push!(ns, rename_node(oldfile, file, copied))
            inhunk = false; buf = String[]; newfile = false
            oldfile = ""; copied = false; hunks = 0
            file = replace(String(last(split(l, " "))), r"^b/" => "")
        elseif !inhunk && (startswith(l, "new file mode") || l == "--- /dev/null")
            newfile = true
        elseif !inhunk && (startswith(l, "rename from ") || startswith(l, "copy from "))
            # The names on their own lines, whole: the `diff --git` line is
            # split on a space, and a name with one in it is not safe there.
            oldfile = String(l[(findfirst(' ', l) + 6):end])
            copied = startswith(l, "copy")
        elseif !inhunk && (startswith(l, "rename to ") || startswith(l, "copy to "))
            file = String(l[(findfirst(' ', l) + 4):end])
        elseif startswith(l, "@@")
            inhunk && push!(ns, hunk_node(file, buf, pending_range, pending_old, pending_func,
                                          url, head, newfile, oldfile))
            hunks += 1
            # What follows the second `@@` is git's function context: the
            # line it found above the hunk in the old file - by default the
            # nearest one that starts with a letter, `_` or `$`, or what the
            # file's `diff=` attribute names as one. The same line `diff -p`
            # prints, from a checkout and from GitHub's copy alike, so it is
            # read off the header rather than guessed from the hunk.
            m = match(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(?: (.*))?$", String(l))
            rng = m === nothing ? (0, 0) : hunk_span(m[3], m[4])
            old = m === nothing ? (0, 0) : hunk_span(m[1], m[2])
            pending_range, pending_old = rng, old
            pending_func = m === nothing || m[5] === nothing ? "" : String(rstrip(m[5]))
            inhunk = true
            buf = String[]
        elseif inhunk
            push!(buf, String(l))
        end
    end
    inhunk && push!(ns, hunk_node(file, buf, pending_range, pending_old, pending_func,
                                  url, head, newfile, oldfile))
    inhunk || hunks > 0 || isempty(oldfile) || push!(ns, rename_node(oldfile, file, copied))
    mark_moved!(ns)
    isempty(ns) || uninert(ctl) || pushfirst!(ns, ctlnode(ctl))
    ns
end

"A side of an `@@` header: a count left out is one line; a start is always there."
hunk_span(a, n) = (parse(Int, something(a)), n === nothing ? 1 : parse(Int, n))

"""A file's two names as `git diff --stat` prints a rename:
`arch/{i386 => x86}/Makefile`, the part in common on each side kept outside
the braces - cut at a `/`, never inside a name - and `old => new` whole when
the two share no directory at either end. git's `pprint_rename`, so the
header reads as the stat the reader has seen; a name that has not changed is
itself."""
function rename_name(old::AbstractString, new::AbstractString)
    (isempty(old) || old == new) && return String(new)
    a, b = collect(old), collect(new)
    # The common prefix, back to the last `/` in it; the common suffix,
    # forward to the first `/` in it - both so a directory is what moves
    # outside the braces, not the half of a name two files happen to share.
    pfx = 0
    for i in 1:min(length(a), length(b))
        a[i] == b[i] || break
        a[i] == '/' && (pfx = i)
    end
    sfx = 0
    for i in 0:(min(length(a), length(b)) - 1)
        a[end - i] == b[end - i] || break
        a[end - i] == '/' && (sfx = i + 1)
    end
    pfx + sfx == 0 && return string(old, " => ", new)
    mid(v) = String(v[(pfx + 1):max(pfx, length(v) - sfx)])
    string(String(a[1:pfx]), "{", mid(a), " => ", mid(b), "}", String(a[(end - sfx + 1):end]))
end

"""The header a file that moved whole gets - renamed, or copied, and not a
line of it changed - so the move is on screen at all: no hunk means no node,
and the file was gone from the diff. A header alone, with no `file`, which is
what `[`/`]`, the pin and `attach_comments` step over, as they do the
`inert` note; `o` and `C` have no line to go to in it."""
function rename_node(old::String, new::String, copied::Bool)
    n = Node(string(rename_name(old, new), "  ", copied ? "copied" : "renamed"), "", :diff,
             false)
    n.meta["oldfile"] = old
    n.meta["rename"] = new
    n
end

"One hunk of `hunk_nodes`, as the node the pane folds."
function hunk_node(file::String, buf::Vector{String},
                   rng::Tuple{Int,Int}, old::Tuple{Int,Int}, func::String,
                   url::AbstractString, head::AbstractString, newfile::Bool,
                   oldfile::String = "")
    adds = count(l -> startswith(l, "+") && !startswith(l, "+++"), buf)
    dels = count(l -> startswith(l, "-") && !startswith(l, "---"), buf)
    n = Node("", join(buf, "\n"), :diff, true)
    n.meta["file"] = file
    n.meta["func"] = func
    # Counted once, for the pane's border to add up (`diff_size`).
    n.meta["lines"] = (adds, dels)
    n.meta["start"] = rng[1]
    n.meta["count"] = rng[2]
    # The old-side range as well, so a comment left on a deleted line - which
    # GitHub anchors to the LEFT side - can be placed too.
    n.meta["ostart"] = old[1]
    n.meta["ocount"] = old[2]
    n.meta["body"] = join(buf, "\n")      # the hunk itself, without context
    n.meta["up"] = 0
    n.meta["down"] = 0
    n.meta["url"] = String(url)
    n.meta["head"] = String(head)
    n.meta["newfile"] = newfile
    isempty(oldfile) || oldfile == file || (n.meta["oldfile"] = oldfile)
    n.header = hunk_header(n)
    n
end

"""The file a hunk's header names: the new name, with the old one it was
renamed or copied from in `git diff --stat`'s braces when git saw one. The
one place the old name is said; `file` stays the new one, which is what the
checkout is read by and GitHub anchors its comments to."""
hunk_file(n::Node) = rename_name(jstr(n.meta, :oldfile, ""), jstr(n.meta, :file, ""))

"""The rows of a hunk, as drawn now, that are a moved line, each with the
ranges of it that differ from the line it moved to or from: `mark_moved!`'s
indices into the body, moved down by the `up` rows of context `[` has put over
it."""
function hunk_moved(n::Node)
    v = get(n.meta, "moved", nothing)
    v isa Dict{Int,Vector{UnitRange{Int}}} || return Dict{Int,Vector{UnitRange{Int}}}()
    up = jint(n.meta, :up, 0)
    Dict{Int,Vector{UnitRange{Int}}}(k + up => r for (k, r) in v)
end

# --- moved lines ---------------------------------------------------------------
#
# A block of lines taken out of one place and put down in another is the one
# change a diff's two colours misreport: a function moved to another file is
# nine red lines and nine green ones, and reading each is reading nothing.
# `git diff --color-moved` marks them, in a colour of their own, and this
# begins as its `blocks` rule: a run of `-` lines that is, line for line, a run
# of `+` lines somewhere in the diff - the same hunk or another file - and long
# enough to be a move rather than a coincidence, which git puts at twenty
# letters and digits across the block (`COLOR_MOVED_MIN_ALNUM_COUNT`), so a `}`
# or an `end` taken out here and put in there is not one.
#
# Then two things git's rule does not do, because a function is seldom moved
# untouched. A line is the same line re-indented: the block that moved into a
# module is still a move, with nothing in it to read (git's
# `--color-moved-ws=allow-indentation-change`, without its demand that every
# line shift alike). And a block runs on through a line that was *edited* on
# the way - alike to its pair by `word_marks`' measure, the one the word marks
# already use - and the words that differ are marked on both sides, as they
# are between a `-` line and the `+` line it became. The twenty letters are
# counted on the lines that match exactly: the edited lines ride along with a
# move, and never make one by themselves, which is what keeps two functions of
# the same shape from reading as one moved.
#
# Found once over the whole diff, in `hunk_nodes`, and kept on each hunk by
# the indices into its `body` - not its rows, which `[`/`]` moves - so the
# draw reads it off and pairs no words on it with its neighbours: its pair is
# the line it moved to.

"The lines of a hunk's body that are a `+` or a `-`, by sign."
function moved_lines(ns::Vector{Node})
    # Every changed line of the diff, in order, as (hunk, line in its body,
    # sign, text past the marker); a hunk's `body` is what the parse read, and
    # what stays under `[`/`]`.
    hunks = Int[]; lines = Int[]; signs = Char[]; texts = String[]
    for (i, n) in enumerate(ns)
        haskey(n.meta, "start") || continue
        checkpoint()
        for (k, l) in enumerate(split(jstr(n.meta, :body, ""), "\n"))
            c = isempty(l) ? ' ' : l[1]
            (c == '+' || c == '-') || continue
            push!(hunks, i); push!(lines, k); push!(signs, c); push!(texts, String(l[2:end]))
        end
    end
    (hunks, lines, signs, texts)
end

"""How a line of a moved block stands to its pair on the other side: `:same`
for the same line, its indentation aside; `:alike` for one edited on the way,
with the ranges of each - into the line as drawn, marker and all - that
differ; `nothing` for a line that is another line. The ranges are
`word_marks`', measured past the indentation and put back where they were."""
function moved_pair(a::String, b::String)
    sa, sb = lstrip(a), lstrip(b)
    none = UnitRange{Int}[]
    sa == sb && return (:same, none, none)
    sc, ra, rb = word_marks(sa, sb)
    sc < 0.5 && return nothing
    back(r, s, l) = (first(r) + 1 + ncodeunits(l) - ncodeunits(s)):(last(r) + 1 + ncodeunits(l) - ncodeunits(s))
    (:alike, [back(r, sa, a) for r in ra], [back(r, sb, b) for r in rb])
end

"""Marks `moved` on each hunk of `ns`: the indices into its body of the lines
that are a block moved from or to somewhere else in the diff, each with the
ranges of it that differ from its pair. See the note over `moved_lines`."""
function mark_moved!(ns::Vector{Node})
    hunks, lines, signs, texts = moved_lines(ns)
    N = length(texts)
    N == 0 && return ns
    # Where each text is found on each side, its indentation aside.
    at = Dict{Tuple{Char,String},Vector{Int}}()
    for j in 1:N
        push!(get!(at, (signs[j], String(lstrip(texts[j]))), Int[]), j)
    end
    # `j` follows `p` in the diff with nothing between: the next changed line
    # of the same hunk and sign, in the body, is the line after it.
    follows(j, p) = j == p + 1 && hunks[j] == hunks[p] && signs[j] == signs[p] &&
                    lines[j] == lines[p] + 1
    alnum(s) = count(c -> isletter(c) || isdigit(c), s)
    moved = falses(N)
    marks = Dict{Int,Vector{UnitRange{Int}}}()
    # The block being read, the lines on the other side that could still be
    # the block's pair (`pmb`, as git names them: the one matched to the
    # block's last line), and the letters of its exactly matched lines so
    # far. Mutated in place and never assigned again, so no closure boxes them.
    block, pmb, letters = Int[], Int[], Ref(0)
    for j in 1:(N + 1)
        # The one loop here that is long: three seconds over a diff of forty
        # thousand lines, every line asking each place its text is found on
        # the other side. A `checkpoint` a line is a clock read, and lets the
        # key that moved off this diff be read, and stop it.
        checkpoint()
        # A block runs on while the line continues it and, on the other
        # side, some match of the block so far continues too: the same line
        # first, and an edit of it when no match has the same line.
        if j <= N && !isempty(block) && follows(j, block[end])
            on = [p + 1 for p in pmb if p < N && follows(p + 1, p) && !moved[p + 1]]
            same = [q for q in on if lstrip(texts[q]) == lstrip(texts[j])]
            next = !isempty(same) ? same : [q for q in on if moved_pair(texts[j], texts[q]) !== nothing]
            if !isempty(next)
                copy!(pmb, next); push!(block, j)
                isempty(same) || (letters[] += alnum(texts[j]))
                continue
            end
        end
        if letters[] >= 20
            # The pairs, read back from the match: the block's lines and
            # the other side's, in step - and the lines before either, while
            # they are alike, which a block seeded on the same line could not
            # start with.
            len = length(block)
            pairs = [(block[i], pmb[1] - len + i) for i in 1:len]
            x, y = pairs[1]
            while x > 1 && y > 1 && follows(x, x - 1) && follows(y, y - 1) &&
                  !moved[x - 1] && !moved[y - 1] && moved_pair(texts[x - 1], texts[y - 1]) !== nothing
                x -= 1; y -= 1
                pushfirst!(pairs, (x, y))
            end
            for (x, y) in pairs
                moved[x] = moved[y] = true
                m = something(moved_pair(texts[x], texts[y]))
                marks[x] = m[2]; marks[y] = m[3]
            end
        end
        empty!(block); empty!(pmb); letters[] = 0
        j <= N || break
        moved[j] && continue
        cands = get(at, (signs[j] == '+' ? '-' : '+', String(lstrip(texts[j]))), nothing)
        cands === nothing && continue
        for q in cands
            moved[q] || push!(pmb, q)
        end
        isempty(pmb) && continue
        push!(block, j); letters[] = alnum(texts[j])
    end
    for j in 1:N
        moved[j] || continue
        d = get!(ns[hunks[j]].meta, "moved", Dict{Int,Vector{UnitRange{Int}}}())
        (d::Dict{Int,Vector{UnitRange{Int}}})[lines[j]] = marks[j]
    end
    ns
end

"""A hunk's header, from what its node carries: the file, the new-side range,
how many lines it adds and takes away, how far `[`/`]` has widened it, and the
tally of threads `attach_comments` hung under it. One builder, because three
places make one - the parse, the tally, the widening - and the widening used
to rebuild it by hand and lose the counts on the way. The function git named
is not on it: that is a row of its own under the header (`hunk_func`), where
its column 0 is the diff's."""
function hunk_header(n::Node)
    m = n.meta
    up, down = jint(m, :up, 0), jint(m, :down, 0)
    string(hunk_file(n), "  @@ ", jint(m, :start, 0), ",", jint(m, :count, 0), " @@",
           hunk_counts(n), up > 0 ? string("  ↑", up) : "",
           down > 0 ? string("  ↓", down) : "") * row(get(m, "tally", ""))
end

"The `+3 -1` of a hunk's header, as the pin over a scrolled hunk says it too."
function hunk_counts(n::Node)
    v = get(n.meta, "lines", nothing)
    adds, dels = v isa Tuple{Int,Int} ? v : (0, 0)
    string("  +", adds, " -", dels)
end

"""The function git named over the hunk, as `diff -p` prints it after the
second `@@`, while it still holds: `[` widening the hunk upwards puts other
lines between that line and the first one shown - the function itself, or the
one before it - so once `up` is past 0 it is said nowhere. Empty for a hunk
git named none over."""
hunk_func(n::Node) = jint(n.meta, :up, 0) > 0 ? "" : jstr(n.meta, :func, "")

"""The row that says `inert` found something, for the top of a diff.

The first row, not the last: a long diff pushes the bottom off the screen, and
this is a fact about what follows and a reason to read it differently. A plain
node with no `file`, which is what `[`/`]`, `C` and `attach_comments` all step
over.

Carriage returns alone are a file's line endings, and said as that, in the
quieter face; an escape or a bell is somebody's bytes aimed at a terminal, and
a character that prints nothing can make a line read as other than it is.
"""
function ctlnode(n)
    plural(k, one) = string(k, " ", one, k == 1 ? "" : "s")
    parts = String[]
    n.cr == 0 || push!(parts, n.ctl == 0 && n.other == 0 ?
        string(plural(n.cr, "carriage return"), ", drawn as ^M: some line endings are \\r") :
        string(plural(n.cr, "carriage return"), " (^M)"))
    n.ctl == 0 || push!(parts, string(plural(n.ctl, "control character"), " (^[ ^G ...)"))
    n.other == 0 || push!(parts, string(plural(n.other, "other unprintable character"),
                                        ", left as they are"))
    face = n.ctl == 0 && n.other == 0 ? THEME.waiting : THEME.blocked
    Node(faced(string(join(parts, " · "), " in this diff"), face), "", :plain, true)
end

"""
    hunk_marks(n) -> Dict{Int,Tuple{Int,Int}}

Which row of a hunk each of its comment threads hangs off: the index into the
node's own lines, and how many threads there are open and settled on it.

The inverse of `hunk_line_at`, and it walks the hunk the same way, so the two
agree about which row is line 544 - including after `[`/`]` has widened the hunk
with context, which moves every row and no line number.

A comment left on the old side is matched against the old numbering, which is
where a remark on a deleted line lives; a context row carries both numbers and
answers to either.
"""
function hunk_marks(n::Node)
    ms = get(n.meta, "cmarks", nothing)
    out = Dict{Int,Tuple{Int,Int}}()
    # As `diff_nodes` writes it; the `isa` is the type from here on - tested
    # on its own, since inside an `&&` it narrows nothing after it.
    ms isa Vector{Tuple{Int,Bool,Bool}} || return out
    haskey(n.meta, "start") || return out
    up = jint(n.meta, :up, 0)
    start = jint(n.meta, :start, 0)
    newno = start - up
    oldno = jint(n.meta, :ostart, start) - up
    for (k, l) in enumerate(split(n.raw, "\n"))
        del, add = startswith(l, "-"), startswith(l, "+")
        for (line, right, done) in ms
            hit = right ? (!del && newno == line) : (!add && oldno == line)
            hit || continue
            (a, b) = get(out, k, (0, 0))
            out[k] = done ? (a, b + 1) : (a + 1, b)
        end
        del ? (oldno += 1) : add ? (newno += 1) : (oldno += 1; newno += 1)
    end
    out
end

"""One line's worth of that, as it is drawn at the end of the row.

The same two marks the hunk header carries, so a count on a header and a mark on
a line read as the same thing said at two grains. A lone open thread says
nothing here: its `💬` stands in the gutter, over the pane's border (`rows`),
and `💬` at the end of the row as well is it said twice. Two or more say their
count, and a settled thread its tick, dim.
"""
markof(m::Union{Nothing,Tuple{Int,Int}}) =
    m === nothing ? row("") :
    (m[1] <= 1 ? row("") : "  " * faced(string("💬", m[1]), THEME.accent)) *
    (m[2] == 0 ? row("") : "  " * faced(string("✓", m[2] == 1 ? "" : m[2]), THEME.dim))

"""Where a review comment was pointing: `file.jl:544`, or empty for a plain one.

Falls back to `original_line` when `line` is null, which is how an outdated
comment arrives - it is the wrong line in today's file, but it is the only
number the comment has, and printing nothing there reads as a bug.
"""
function comment_loc(c)
    p = jstr(c, :path, "")
    isempty(p) && return row("")
    ln = something(get(c, "line", nothing), get(c, "original_line", nothing), "?")
    "  " * faced(string(last(split(p, '/')), ":", ln), THEME.accent)
end

"""Header for one review comment, as it is drawn under its hunk: who, when and
a peek. Not where it pointed - the hunk it hangs off is where, which is the
whole of what `place_comments` is for."""
function comment_header(c)
    who = get(something(get(c, "user", nothing), Dict{String,Any}()), "login", "?")
    at = when_str(jstr(c, :created_at, ""))
    peek = strip(first(replace(jstr(c, :body, ""), r"\s+" => " "), 48))
    (string(who, "  ", at, "   ", peek), string(who, "  ", at))
end

"""
    place_comments(hunks, it) -> Vector{Node}

Hang each review comment off the hunk it was left on.

A review comment carries the file and line it points at, so it belongs against
the code - not at the end of a chronological thread, which is where the `h`
pane necessarily puts it, several screens away from the change it is a question
about.

`line` is the position in the file as it now stands. On a comment left against
a line that has since changed it is null, and only `original_line` survives -
which is a position in a diff that no longer exists. Those are gathered under a
single folded header at the end rather than guessed at: placing one against
whatever now occupies that line number would attach the discussion to unrelated
code, which is worse than not placing it.

Replies are threaded by `in_reply_to_id`; the API returns them flat and in
creation order, and a reply carries the same anchor as its parent.
"""
function place_comments(hunks::Vector{Node}, it::Item)
    cs = try
        Events.review_comments(it.url)
    catch
        return hunks                # the diff is still worth reading without them
    end
    # Which of them are settled. Its own request because REST does not know -
    # resolution is a property of the thread and only GraphQL carries it - and
    # its own failure, because a diff with every comment shown is still a diff.
    done_ = try
        Events.resolved_comments(it.url)
    catch
        Set{Int}()
    end
    attach_comments(hunks, cs, it.url, done_)
end

"The placement itself, given the comments - so it can be tested without GitHub."
function attach_comments(hunks::Vector{Node}, cs, url::AbstractString,
                         resolved::Set{Int} = Set{Int}())
    isempty(cs) && return hunks
    replies = Dict{Any,Vector{Any}}()
    tops = Any[]
    for c in cs
        r = get(c, "in_reply_to_id", nothing)
        r === nothing ? push!(tops, c) : push!(get!(replies, r, Any[]), c)
    end

    "The hunk a comment points into, by file and by the side it was left on."
    function findhunk(c)
        path = jstr(c, :path, "")
        line = get(c, "line", nothing)
        line === nothing && return nothing        # outdated: nothing to point at
        right = jstr(c, :side, "RIGHT") != "LEFT"
        for (i, n) in enumerate(hunks)
            jstr(n.meta, :file, "") == path || continue
            st_ = jint(n.meta, right ? :start : :ostart, 0)
            ct = jint(n.meta, right ? :count : :ocount, 0)
            st_ <= line <= st_ + max(ct, 1) - 1 && return i
        end
        nothing
    end

    emit!(out, c, depth) = begin
        (hdr, src) = comment_header(c)
        made = body_nodes!(Node[], hdr, strip(jstr(c, :body, "")),
                           jstr(c, :html_url, url), true, depth)
        made[1].meta["src"] = src
        made[1].meta["byline"] = src
        made[1].meta["comment_id"] = get(c, "id", nothing)
        made[1].meta["at"] = jstr(c, :created_at, "")
        append!(out, made)
        for r in get(replies, get(c, "id", nothing), ())
            emit!(out, r, depth + 1)
        end
    end

    byhunk = Dict{Int,Vector{Any}}()
    orphans = Any[]
    for c in tops
        i = findhunk(c)
        i === nothing ? push!(orphans, c) : push!(get!(byhunk, i, Any[]), c)
    end

    isdone(c) = Int(something(get(c, "id", 0), 0)) in resolved

    out = Node[]
    for (i, n) in enumerate(hunks)
        here = get(byhunk, i, ())
        live = [c for c in here if !isdone(c)]
        settled = [c for c in here if isdone(c)]
        # Two marks, because they say different things: a conversation waiting
        # for an answer is why you are reading the hunk, and one that was
        # answered is why you can stop.
        # Kept as well as drawn: `[`/`]` rebuilds this header from the meta,
        # and `hunk_header` reads the tally from there with the rest.
        n.meta["tally"] =
            (isempty(live) ? row("") : "  " * faced(string("💬", length(live)), THEME.accent)) *
            (isempty(settled) ? row("") : "  " * faced(string("✓", length(settled)), THEME.dim))
        # A node here that is not a hunk - the message over a one-commit diff,
        # the `inert` note - has no threads and keeps the header it has.
        n.header = haskey(n.meta, "start") ? hunk_header(n) : n.header * n.meta["tally"]
        # And the line each thread points at, so the hunk says *where* it is
        # being talked about and not only that it is. Kept as the line number
        # and the side rather than as a row of the hunk, because `[`/`]` widens
        # the hunk upwards and every row index would move.
        marks = Tuple{Int,Bool,Bool}[]
        for c in here
            line = get(c, "line", nothing)
            line === nothing && continue
            push!(marks, (Int(line),
                          jstr(c, :side, "RIGHT") != "LEFT",
                          isdone(c)))
        end
        isempty(marks) || (n.meta["cmarks"] = marks)
        push!(out, n)
        for c in live
            emit!(out, c, n.depth + 1)
        end
        if !isempty(settled)
            # Under the hunk they belong to rather than in a pile at the end:
            # resolved is not the same as irrelevant, and the code it was about
            # is the thing that makes it readable at all. Closed, so it costs a
            # row rather than a screen.
            h = Node(faced(string("\u2713 ", length(settled), " resolved",
                                  length(settled) == 1 ? "" : " threads"), THEME.dim),
                     "", :plain, false, n.depth + 1)
            push!(out, h)
            for c in settled
                emit!(out, c, n.depth + 2)
            end
        end
    end
    # Comments whose line is gone. Split the same way, because the two are not
    # the same thing to walk past: a settled conversation about code that has
    # since changed is over twice over, while an open one is a remark nobody
    # answered and the line moving out from under it did not make it moot.
    for (group, label) in ((filter(!isdone, orphans),
                            string(count(!isdone, orphans), " comment",
                                   count(!isdone, orphans) == 1 ? "" : "s",
                                   " on lines that have since changed")),
                           (filter(isdone, orphans),
                            string("\u2713 ", count(isdone, orphans), " resolved, on lines",
                                   " that have since changed")))
        isempty(group) && continue
        # Folded, and folding now hides the run nested under it, so this really
        # does put them away.
        push!(out, Node(faced(label, THEME.dim), "", :plain, false))
        for c in group
            emit!(out, c, 1)
        end
    end
    out
end

# --- what has been pushed since you last looked ------------------------------
#
# The third question about an item, after "what is it" and "what does it
# change": *what changed since I was here*. The thread answers it for the
# conversation - the rule `e` leaves behind - and nothing answered it for the
# branch, which is where it matters most: you already know what the pull request
# does, and what you came back for is the rebase.
#
# It needs two commits and a checkout. The new head rides in on the item
# (`headRefOid`, selected by every lane); the old one is `done_head`, written by
# `e` and by nothing else - or, where `e` wrote none, the refresh's copy on the
# row, `read_head`, the head as of the stamp or the floor the thread's rule is
# drawn at. An item that has neither has no view here and says so - that is
# the honest answer for a pull request nobody has marked done yet, and it
# becomes a real one the first time `e` is pressed on it.

"""One line's worth of `git range-diff`, coloured by which range it is in.

Column five is the *outer* marker - whether this line belongs to the old range,
the new one, or both - and column six is the inner diff the two ranges share.
The outer one is what this view is about, so it is what gets the colour: green
is what the new commits do and the old ones did not, red is the other way
round, and an unmarked line is a change both versions make and neither of them
is the reason you are looking.
"""
function rangeline(l::AbstractString)
    ncodeunits(l) >= 5 || return row(l)
    o = codeunit(l, 5)
    o == UInt8('+') && return faced(l, THEME.diff_add)
    o == UInt8('-') && return faced(l, THEME.diff_del)
    occursin(r"^\s*@@", l) ? faced(l, THEME.diff_meta) : row(l)
end

"""How `git range-diff` marks each pair of commits, and what it means here.

Padded to ten in the header rather than to nine, because "unchanged" is nine
characters long and ran straight into the sha beside it. A function rather than
a `Dict` for the reason `rev_mark` is one: a table of colours built when the
module loads is built before the theme is read.
"""
range_mark(c::Char) =
    c == '=' ? (THEME.dim, "unchanged") :
    c == '!' ? (THEME.waiting, "changed") :
    c == '<' ? (THEME.diff_del, "gone") :
    c == '>' ? (THEME.diff_add, "new") : nothing

"""Where one pair of commits ends and the next begins in `git range-diff` output.

**There is no porcelain mode.** `git range-diff -h` on 2.54.0 offers
`--no-dual-color`, `--creation-factor`, `--left-only`/`--right-only`, `--notes`
and the ordinary diff-format options - and those last apply to the *inner*
diffs, so `--raw` or `-z` would destroy the patch text that is the whole point
while leaving the pair header exactly as it is. So this reads the human output,
and the only question is which invariant to lean on.

Not the shape of the header, which is what two bugs came from. Past nine commits
git right-aligns the numbers, so every row of a ten-commit range-diff is
indented by one and an anchored `^` plus a digit matched none of them - a rebase
came out as "no textual change". Allowing leading whitespace instead then matched the
*wrong* lines: a diff whose own content looks like a range-diff header - which
`cli/test/suite/since.jl` is now full of - was read as three commits where git
reported one, and the real diff went under an invented heading.

The invariant that holds is the indent. Every line of an inner diff is indented
by exactly four spaces before its dual-color marker; a pair header's leading
spaces are number padding and there are `len(string(n)) - 1` of them. So four
spaces means body, and nothing else does. It fails only for a range of ten
thousand commits or more, where the padding reaches four - at which point the
pane shows one unfolded node rather than an invented structure, which is the
right way round.

`git range-diff -s` is the escape hatch if this ever needs more: it prints the
pair headers and nothing else, so splitting the full output at exactly those
lines needs no pattern at all. It is not used because it pays for the whole
cost matrix a second time, and that is the expensive half of a range-diff.
"""
const RANGE_PAIR =
    r"^(?! {4})\s*(\d+|-):\s+(\S+)\s+([=!<>])\s+(\d+|-):\s+(\S+)\s*(.*)$"

"""`git range-diff` output as one node per commit.

The same grain the diff pane uses for hunks and for the same reason: a commit is
the unit you move between with `n`/`N`, and a rebase of forty is forty things to
walk rather than one wall of text. A commit the rebase left alone folds to its
header, which is all anybody wants of it. One of the gone ones that is in
`landed` says that instead: it is not in the branch, and it was not lost.
"""
function rangediff_nodes(txt::AbstractString; landed::Vector{String} = String[])
    txt, ctl = inert(txt)
    ns, buf = Node[], String[]
    flush!() = if !isempty(ns) && !isempty(buf)
        # Coloured when it is drawn, by `rangeline`, line by line.
        ns[end].raw = join(buf, "\n")
        ns[end].meta["range"] = true
        empty!(buf)
    end
    for l in split(txt, "\n")
        m = match(RANGE_PAIR, String(l))
        if m === nothing
            isempty(ns) || push!(buf, String(l))
            continue
        end
        flush!()
        # Every group but the last is required, and the last matches empty.
        oldsha, mark = something(m[2]), something(m[3])
        newsha, subj = something(m[5]), something(m[6])
        (col, what) = something(range_mark(first(mark)), (Face(), String(mark)))
        mark == "<" && any(s -> startswith(s, oldsha), landed) && ((col, what) = (THEME.settled, "landed"))
        # Which sha to show: the one that still exists. A commit the rebase
        # dropped has no new sha and a commit it added has no old one, and
        # `-------` is not something to put in front of a subject line.
        sha = newsha == "-------" ? oldsha : newsha
        byline = faced(rowpad(what, 10), col) * faced(first(sha, 8), THEME.dim)
        # Open where the pair differs. A new commit has no pair to differ
        # from and neither has one that is gone, so what is under either - its
        # own diff, which `lone_patches` put there - is the whole commit, and
        # folds like an unchanged one.
        n = Node(byline * "  " * subj, "", :plain, first(mark) == '!')
        n.meta["src"] = string(what, "  ", first(sha, 8), "  ", subj)
        # What `o` opens, anywhere on the node: the pair is one commit.
        n.meta["sha"] = String(sha)
        # No `byline`: an open header is drawn as its byline in place of the
        # peek, because the peek repeats the first row of the body. The subject
        # here is not a peek - the body is the commit's diff, and its title is
        # on no row of that - so the whole header stays when the node opens.
        push!(ns, n)
    end
    flush!()
    isempty(ns) || uninert(ctl) || pushfirst!(ns, ctlnode(ctl))
    ns
end

"""`git range-diff` output with the own diff of each commit that has no pair -
one that is new, one that is gone - under its header, indented as an inner
diff is.

git prints a commit with nothing on the other side - `-:  ------- > 2:  abc`,
`2:  abc < -:  -------` - as its header and nothing else, since the whole of
it is new or gone and printing it is noise in a rebase of forty. Here such a
commit is one node, folded, and opening it should show what it does, or did,
rather than nothing: a commit dropped from a branch is the one nothing else
on screen can show, being in neither the diff nor the history any more. Four
spaces is what `RANGE_PAIR` reads as body, so no line of the patch can be
taken for a header; column five is then the patch's own `+` or `-`, which
`rangeline` colours as the diff pane would, rather than the outer marker
every line of such a commit would share.
"""
function lone_patches(repo::AbstractString, txt::AbstractString)
    out = String[]
    for l in split(txt, "\n")
        push!(out, l)
        m = match(RANGE_PAIR, l)
        (m === nothing || !(m[3] in (">", "<"))) && continue
        # Whichever side has the commit; the other is `-------`.
        sha = String(something(m[3] == ">" ? m[5] : m[2]))
        # A `git show` that fails says so where the patch would be: skipped,
        # it was a header over nothing, as if the commit had done nothing.
        patch = try
            git(repo, "show", "-M", "--no-color", "--no-ext-diff", "--format=",
                "--src-prefix=a/", "--dst-prefix=b/", sha)
        catch e
            string("could not show it:\n", git_said(e))
        end
        for pl in split(strip(==('\n'), patch), "\n"; keepempty = false)
            push!(out, string("    ", pl))
        end
    end
    join(out, "\n")
end

"""The whole branch then and now as one node, ahead of its commits.

Pairing commits is the right grain for a rebase and the wrong one for a squash
or a commit rewritten past recognition: those come out as gone commits and new
ones, each whole, and the change between them is on no row. This node is that
change - the plain diff when the base did not move, the branch's diff against it
then against its diff now when it did (`branch_whole`). Open when some commit
went unpaired, which is when the list cannot say it; folded otherwise, since a
rebase the pairs explain needs it only to be sure.
"""
function whole_node(repo, old, new, base, mv, txt)
    unpaired = any(l -> (m = match(RANGE_PAIR, l); m !== nothing && m[3] in ("<", ">")),
                   split(txt, '\n'))
    w = try
        branch_whole(repo, old, new; base = base, moved = mv.moved, stood = mv.stood)
    catch e
        return failednode("could not diff the whole branch", git_said(e))
    end
    # Control characters are made inert as everywhere, and said once - by
    # the commits' own nodes, which carry the same lines.
    body, _ = inert(w.text)
    what = w.kind === :diff ? "head to head, the plain diff: the base did not move" :
           string("the branch's diff then against now, each from ", base)
    n = Node(faced(rowpad("whole", 10), THEME.waiting) * faced(what, THEME.dim),
             isempty(strip(body)) ? "    the two do the same" : body, :plain, unpaired)
    n.meta["range"] = true
    n.meta["src"] = string("whole  ", first(old, 8), " → ", first(new, 8))
    n.meta["sha"] = String(new)
    n
end

"""What has been pushed to this branch since the done mark was made.

Every way this can have nothing to show is a sentence rather than an empty pane
or an error, because each of them is a different thing to do about it: press
`e`, pin a checkout, or nothing at all because nothing was pushed.
"""
function pushed_nodes(it::Item; from::Union{Nothing,AbstractString} = nothing,
                      since::AbstractString = "you last looked")
    has_diff(it) || return [Node(string("no pushes - this is ", not_pr(it)), "", :plain, true)]
    old = from === nothing ? done_head(it.url) : String(from)
    old === nothing && !isempty(it.read_head) && (old = it.read_head)
    old === nothing &&
        return [Node("nothing to compare against yet",
                     "This view is the diff between the head commit you last " *
                     "looked at and the head commit now, and the first half of " *
                     "that is written by `e`.\n\nMark it done once and the next " *
                     "time it comes back unread, this pane is the rebase.",
                     :md, true)]
    new = head_sha(it)
    isempty(new) &&
        return [failednode("could not determine the head commit",
                           string("You last saw ", first(old, 8),
                                  "; GitHub did not answer with what it is now."))]
    old == new &&
        return [Node(string("nothing pushed since ", since),
                     string("The branch is still at `", first(new, 8),
                            "`, which is where it was when you marked this done.\n\n" *
                            "`h` has what has been *said* since then."), :md, true)]
    repo = repo_path(it.repo)
    repo === nothing &&
        return [Node(string("no checkout pinned for ", it.repo),
                     string("The two commits are `", first(old, 8), "` and `",
                            first(new, 8), "`, and diffing them is a local " *
                            "operation - GitHub has no endpoint that compares " *
                            "two heads of the same pull request.\n\nPress `o`, " *
                            "`t` or `T` on this item to pin one, or " *
                            "`wl repo add ", it.repo, " <path>`."), :md, true)]
    rem = remote_for(repo, it.repo)
    for sha in (old, new)
        # An adopted branch's heads were never anywhere but here: nothing
        # serves them, and one that is gone was taken by a `gc`.
        if islocal(it)
            have_commit(repo, sha) && continue
            return [failednode(string("commit ", first(sha, 8), " is not in ", repo),
                               "It was this branch's head, and nothing else has a " *
                               "copy of a branch nobody pushed: a `git gc` has " *
                               "taken it, since nothing points at it any more.")]
        end
        ensure_commit!(repo, sha, it.number; remote = rem) ||
            return [failednode(string("commit ", first(sha, 8), " is not in ", repo),
                               "It could not be fetched either. A head that was " *
                               "force-pushed away is normally still served by " *
                               "sha - see `ensure_commit!` for the measurement - " *
                               "so this is a repository or a network that is not " *
                               "answering rather than a commit that is gone.")]
    end
    # The branch this is to be merged into, brought up to date, because the
    # merge base against it is what separates their commits from its own. Only
    # here: it is one more round trip, and it is worth it exactly when there is
    # a range to measure.
    base = ensure_base!(repo, it.repo, it.base; sha = it.base_sha)
    unasked = ""          # why GitHub did not say what the base has been
    mv = try
        m = branch_moved(repo, old, new; base = base)
        # What the base was then, asked only where it can matter: a rebase
        # whose commits all pair unchanged has no base's commit among them.
        if !isempty(base) && !islocal(it) && base_matters(m)
            former = try
                ensure_shas!(repo, it.repo, Events.former_bases(it.url, it.repo, it.base))
            catch e
                unasked = first(sprint(showerror, e), 200)
                String[]
            end
            isempty(former) || (m = branch_moved(repo, old, new; base = base, former = former))
        end
        m
    catch e
        return [failednode("could not diff the two heads", git_said(e))]
    end
    kind, txt = mv.kind, mv.text
    # What happened, in the order somebody would say it. A rebase whose commit
    # count did not change says so by not mentioning it, which is the common
    # case and the one where the count would be noise.
    # Fewer than before is a branch reset back to a head inside the old one.
    said = kind === :diff && mv.now < mv.then ?
           faced(string(mv.then - mv.now,
                        mv.then - mv.now == 1 ? " commit" : " commits", " taken off"),
                 THEME.waiting) :
           kind === :diff ?
           faced(string(mv.now - mv.then,
                        mv.now - mv.then == 1 ? " commit" : " commits", " added"),
                 THEME.settled) :
           faced(mv.moved > 0 ? "rebased" : "rewritten", THEME.waiting) *
           (mv.moved > 0 ?
            faced(string("  onto ", mv.moved, " newer ",
                         mv.moved == 1 ? "commit" : "commits"), THEME.dim) : row("")) *
           (mv.then == mv.now ? row("") :
            faced(string("  ", mv.now, mv.now == 1 ? " commit" : " commits",
                         ", was ", mv.then), THEME.dim))
    lead = Node(said * "  " * faced(string(first(old, 8), " → ", first(new, 8),
                                           "  since ", since, " · p p picks another"), THEME.dim),
                kind === :diff ?
                "The head you saw is still in this branch's history and the base " *
                "has not moved under it, so this is the plain diff from that head " *
                "to the head now." :
                string("The commits are different objects now, so this is a ",
                       "`git range-diff`: the old commits paired with the new ",
                       "ones, and what differs between each pair. Above them, ",
                       "the whole branch then against now, for what the pairs ",
                       "cannot say - a squash, or a commit rewritten past ",
                       "recognition.",
                       isempty(base) ? "\n\nMeasured from where the two heads " *
                       "meet, because this item has no base branch to measure " *
                       "from - so commits the base gained in between are counted " *
                       "here as pushed." :
                       string("\n\nEach side is measured from ",
                              # A sha is the base where GitHub saw it with
                              # the head, which is `ensure_base!`'s first
                              # answer; a ref, its fallback.
                              startswith(base, "refs/") ? string("`", base, "`") :
                              string("`", it.base, "` at `", first(base, 8), "`"),
                              ", so the base's own commits are the number above ",
                              "rather than rows in the list.",
                              isempty(mv.stood) ? "" :
                              string(" The base the old head stood on is not in it any more - ",
                                     "rewritten, or merged as something else - so the old side is ",
                                     "measured from `", first(mv.stood, 8), "`, where GitHub has ",
                                     "the base as having been."),
                              isempty(unasked) ? "" :
                              string(" GitHub did not say whether that was rewritten, so a commit ",
                                     "here that is gone may be the base's: ", unasked),
                              isempty(mv.landed) ? "" :
                              string(" A commit that has landed is in the base as another commit, ",
                                     "with the same patch; what the base has done to it since is ",
                                     "not looked into."))), :md, false)
    lead.meta["src"] = string(first(old, 8), " → ", first(new, 8))
    lead.meta["url"] = files_link(it)
    ns = kind === :diff ? hunk_nodes(txt, files_link(it); head = new) :
                          rangediff_nodes(lone_patches(repo, txt); landed = mv.landed)
    isempty(ns) && (ns = [Node("no textual change", "", :plain, true)])
    kind === :range && pushfirst!(ns, whole_node(repo, old, new, base, mv, txt))
    # The one commit added is the head now, and its message says what it was.
    cn = kind === :diff && mv.now - mv.then == 1 ? commit_node(it, repo, new) : nothing
    cn === nothing || pushfirst!(ns, cn)
    pushfirst!(ns, lead)
    ns
end

"""The diff of a run of the pull request's commits, `first` to `last` - one
commit when they are the same - which a second `d` picks. From the checkout
alone: GitHub's diff by number is the whole pull request, and the picker
listed these from the checkout's own history. Numbered against `last`, so a
comment left here is pinned to the commit it was read at."""
function commits_nodes(it::Item, first_::AbstractString, last_::AbstractString,
                       what::AbstractString)
    repo = repo_path(it.repo)
    repo === nothing && return [Node(string("no checkout pinned for ", it.repo), "", :plain, true)]
    txt = try
        commits_diff(repo, first_, last_)
    catch e
        return [failednode("could not diff those commits", first(sprint(showerror, e), 200))]
    end
    lead = Node(faced(String(what)::String, THEME.waiting) * "  " *
                faced(string("d d picks another, or the whole ", whole_word(it)), THEME.dim),
                "", :plain, true)
    lead.meta["src"] = String(what)
    lead.meta["url"] = files_link(it)
    ns = hunk_nodes(txt, files_link(it); head = last_)
    isempty(ns) && (ns = [Node("no textual change", "", :plain, true)])
    cn = first_ == last_ ? commit_node(it, repo, last_) : nothing
    cn === nothing || pushfirst!(ns, cn)
    pushfirst!(ns, lead)
    ns
end

"""What `y` copies off a hunk: the pull request's files tab, or the compare
page an adopted branch's pull request would be opened from."""
files_link(it::Item) = islocal(it) ? weblink(it) : string(it.url, "/files")

"What a row with no pull request is, for a pane that shows only pull requests."
not_pr(it::Item) = islocal(it) ? "a local branch, not yet a pull request" :
                  isnotice(it) ? string("a ", notice_word(it.notice), " notice, not a pull request") :
                                 "an issue, not a pull request"

"""A load that failed, marked as such.

A background refresh has to be able to tell a fetch that came back from one that
did not: what it does on failure is keep what is already on screen, and the
alternative is replacing a thread somebody is reading with an error about a
request they never asked for.
"""
function failednode(header::AbstractString, body::AbstractString)
    n = Node(String(header), String(body), :plain, true)
    n.meta["failed"] = true
    n
end

"""What `mode` shows for `it`, as nodes.

The thread and what was pushed are about the item's repository, and say so on
each node, which is what makes a `#123` or a sha in them a link to it
(`autolink`). The diff is code and the checks are logs, whose hex runs are
tree hashes and build ids, and neither is told.
"""
function mode_nodes(mode::Symbol, it::Item, at::DateTime; fresh::Bool = false,
                    from = nothing, range = nothing)
    ns = mode === :comments ? comment_nodes(it, at; fresh = fresh) :
         mode === :diff     ? (range === nothing ? diff_nodes(it; fresh = fresh) :
                                                   commits_nodes(it, range...)) :
         mode === :pushed   ? (from === nothing ? pushed_nodes(it) :
                                                  pushed_nodes(it; from = from[1], since = from[2])) :
                              check_nodes(it; fresh = fresh)
    if mode in (:comments, :pushed) && !isempty(it.repo)
        for n in ns
            n.meta["repo"] = it.repo
        end
    end
    ns
end

"""Is there a cached copy of what `mode` shows for `it` - anything at all to put
up without a request? The pushed view reads a local checkout and has nothing to
wait for."""
mode_cached(mode::Symbol, it::Item) =
    mode === :comments ? cache_has(thread_key(it.url)) :
    mode === :diff     ? (!has_diff(it) || cache_has(diff_key(it)) ||
                          string(it.url, "@", it.head) in DIFFED) :
    mode === :checks   ? (!it.is_pr || cache_has(checks_key(it.repo, it.number))) : true
