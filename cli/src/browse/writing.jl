
# --- writing ----------------------------------------------------------------

"""
    hunk_numbers_at(st, i, w) -> (old, new, del) or nothing

Both numberings of the diff line under the cursor inside hunk node `i`, and
whether that line is a deletion - the one case where only the old number
names a line that exists.

The cursor is a display row and the hunk is diff lines, so the rows are counted
back to a logical line first - `part == 0` marks the first row of each - and the
hunk is then walked from its own top, which knows where it starts and how far
`[`/`]` has widened it.

On a deleted line `new` is the line the deletion sits before: the place in
the file as it is now where that line used to be, which is where an editor
should land. The old-side number is only right while expansion has added pure
context, which is all it ever adds; a hunk expanded across a deletion would
drift.
"""
function hunk_numbers_at(st::BState, i::Int, w::Int, row::Int = st.nrow)
    n = st.nodes[i]
    haskey(n.meta, "start") || return nothing
    rs = rows(st.nodes, w)
    idx = 0
    for j in 1:min(row, length(rs))
        r = rs[j]
        (r.node == i && !r.header && r.part == 0) && (idx += 1)
    end
    idx == 0 && return nothing
    lines = split(n.raw, "\n")
    idx > length(lines) && return nothing
    up = jint(n.meta, :up, 0)
    start = jint(n.meta, :start, 0)
    newno = start - up
    oldno = jint(n.meta, :ostart, start) - up
    for (k, l) in enumerate(lines)
        del, add = startswith(l, "-"), startswith(l, "+")
        k == idx && return (old = oldno, new = newno, del = del)
        del ? (oldno += 1) : add ? (newno += 1) : (oldno += 1; newno += 1)
    end
    nothing
end

"""
    hunk_line_at(st, i, w) -> (line, side) or nothing

The source line under the cursor inside hunk node `i`, as GitHub anchors a
review comment: the new-side number and `RIGHT`, or on a deleted line the
old-side number and `LEFT`.
"""
function hunk_line_at(st::BState, i::Int, w::Int, row::Int = st.nrow)
    at = hunk_numbers_at(st, i, w, row)
    at === nothing ? nothing : at.del ? (at.old, "LEFT") : (at.new, "RIGHT")
end

"""
    edit_target(st, iw) -> (file, line) or nothing

Where `o` should put the editor's cursor: the file and the new-side line
under the browser's cursor, when that is a hunk of `d` or `p`.

The new side always, even on a deleted line, because the checkout is the file
as it is now and the old side names a line that is not there; the deletion
sits before the line `hunk_numbers_at` gives. A range-diff has no hunks, and
so does the thread, and there this is nothing: the folder is opened instead.
"""
function edit_target(st::BState, iw::Int)
    st.mode in (:diff, :pushed) || return nothing
    i = curnode(st, iw)
    i > 0 || return nothing
    n = st.nodes[i]
    haskey(n.meta, "file") || return nothing
    at = hunk_numbers_at(st, i, iw)
    at === nothing ? nothing : (jstr(n.meta, :file, ""), at.new)
end

"""The commit `o` opens, where the cursor row is one of a list of them: a row
of a push in the thread, a pair of a range-diff anywhere on it, or the one
commit a diff is (`commit_node`) - and `nothing` everywhere else, where `o`
is the checkout.

A push's body is a row per commit, and the row counted back to its commit
the way `hunk_line_at` counts a diff's: first rows of a written line only.
"""
function commit_target(st::BState, iw::Int)
    st.mode in (:comments, :pushed, :diff) || return nothing
    rs = rows(st.nodes, iw)
    isempty(rs) && return nothing
    j = clamp(st.nrow, 1, length(rs))
    i = rs[j].node
    n = st.nodes[i]
    sha = jstr(n.meta, :sha)
    sha === nothing || return sha
    oids = get(n.meta, "oids", nothing)      # a `Vector{String}`, as `push_node` writes it
    oids isa Vector{String} || return nothing  # alone: inside an `&&` it narrows nothing
    rs[j].header && return nothing
    k = count(r -> r.node == i && !r.header && r.part == 0, view(rs, 1:j))
    1 <= k <= length(oids) ? oids[k] : nothing
end

"""The rows of hunk `i` a comment is about: the selection, or the cursor row.

Dragging over a hunk already selects rows - it is how `y` copies several - so a
range comment needs no new gesture, only for `c` to look at what is selected
instead of at where the cursor happens to be. Rows outside the hunk are clipped
rather than refused: a selection that runs off the end of a hunk still says
which lines of it were meant.
"""
function hunk_rows(st::BState, i::Int, w::Int)
    sr = selrange(st)
    sr === nothing && return (st.nrow, st.nrow)
    rs = rows(st.nodes, w)
    lo = hi = 0
    for j in max(1, sr[1]):min(sr[2], length(rs))
        rs[j].node == i && !rs[j].header || continue
        lo == 0 && (lo = j)
        hi = j
    end
    lo == 0 ? (st.nrow, st.nrow) : (lo, hi)
end

"""The lines of the hunk between two display rows, as they would be replaced.

The text of a suggestion, in other words. Deletions are left out - a suggestion
replaces what is on the side being commented on, and a deleted line is not there
any more - and the diff marker goes with them, being a column of the display
rather than of the file.
"""
function hunk_text(st::BState, i::Int, w::Int, lo::Int, hi::Int)
    rs = rows(st.nodes, w)
    out = String[]
    for j in max(1, lo):min(hi, length(rs))
        r = rs[j]
        (r.node == i && !r.header && r.part == 0) || continue
        src = r.src
        isempty(src) && (push!(out, ""); continue)
        startswith(src, "-") && continue
        push!(out, String(SubString(src, nextind(src, 1))))
    end
    out
end

"""What `C` on a line of a hunk comments on: the anchor GitHub takes, and the
lines a suggestion would replace."""
const LineTarget = @NamedTuple{file::String, line::Int, side::String,
                               start::Union{Nothing,Int}, head::String, text::Vector{String}}

"""What `c` writes to, given where the cursor is standing.

One key rather than three, because the answer is never ambiguous: on a review
comment it is a reply, on a hunk it is those lines, and anywhere else it is the
item itself.

A hunk answers with a *range* - one line long unless rows are selected - which
GitHub takes as `start_line`/`line`, and with `text`, the lines as they stand
now, which is what `^r` fills a suggestion with.
"""
function compose_target(st::BState, iw::Int)
    i = curnode(st, iw)
    i == 0 && return (:item, nothing)
    n = st.nodes[i]
    cid = get(n.meta, "comment_id", nothing)
    cid === nothing || return (:reply, cid)
    # A hunk of `d`, or of `p` when it is a plain diff: there the right side
    # is the head now, which is what GitHub anchors a `RIGHT` comment on, so
    # a line of it is as good a target as the same line under `d`. The left
    # side of `d` is the base of the pull request, the same diff GitHub
    # numbers a `LEFT` comment against, so a deleted line is a target too -
    # by its old-side number. The left side of `p` is the head you last saw
    # and not the base, which `compose_action` refuses; a range-diff has no
    # hunks and lands on the item.
    if st.mode in (:diff, :pushed) && haskey(n.meta, "file")
        (lo, hi) = hunk_rows(st, i, iw)
        a = hunk_line_at(st, i, iw, lo)
        b = hunk_line_at(st, i, iw, hi)
        a === nothing && (a = b)
        b === nothing && (b = a)
        if b !== nothing
            # The end of the range is what GitHub calls the line; the start is
            # only sent when there is one, and a range across both sides of the
            # diff is not a thing it accepts.
            first_ = (a !== nothing && a[2] == b[2] && a[1] < b[1]) ? a[1] : nothing
            # What a suggestion would replace: the whole range where there is
            # one, and the anchored line alone where there is not. A one-line
            # suggestion is the commonest kind there is, so standing on a line
            # is enough to fill `^r` in. Nothing on the old side: GitHub does
            # not apply a suggestion to a line that is no longer there.
            # And the commit the number is against, which the thread is pinned
            # to - see `add_review_thread` for what a number without one is.
            return (:line, LineTarget((file = jstr(n.meta, :file, ""), line = b[1], side = b[2],
                            start = first_, head = jstr(n.meta, :head, ""),
                            text = b[2] == "LEFT" ? String[] :
                                   hunk_text(st, i, iw,
                                             first_ === nothing ? hi : lo, hi))))
        end
    end
    (:item, nothing)
end

"""Put the cursor on this item, or say why it cannot go there.

Returns `""` on success, which is what tells the worktree view it may close.
An item the filter is hiding is reached by clearing the filter and saying so -
see below - and one this dashboard does not carry at all is what this reports
on instead.
"""
function select_item!(st::BState, it::Item)
    i = findfirst(x -> x.url == it.url, st.items)
    guest = false
    if i === nothing
        findfirst(x -> x.url == it.url, st.all) === nothing &&
            return string(it.ref, " is not in this dashboard")
        # Asking to go to an item is asking to *see* it, and a filter that hides
        # it is the thing in the way rather than the answer. Told to go to the
        # pull request a worktree belongs to, "it is filtered out" is a refusal
        # to do the one thing that was asked.
        #
        # Shown as the guest - where the sort puts it in the list on screen -
        # rather than by clearing the filters, which it used to: that answered
        # one row by throwing away the list being read, and `\`` to get it back
        # lost the row instead. Whichever axis or search is hiding it, filed and
        # snoozed work included, since those still have a worktree and are
        # exactly what you would be going to look at.
        refilter!(st; guest = it.url)
        guest = true
        i = findfirst(x -> x.url == it.url, st.items)
        i === nothing && return string(it.ref, " could not be shown")
    end
    st.sel = i
    st.focus = :list
    st.jumped = true        # a place `\`` comes back to, and leaves from
    # `window` re-aims the scroll around the cursor, so `top` is left alone,
    # and the pane follows it in `settle!`, after the other view's event.
    st.status = string("went to ", it.ref,
                       guest ? " \u00b7 shown though the filter hides it" : "")
    ""
end

"After a write lands, re-read the thread rather than showing the stale one."
function reread!(st::BState)
    st.loaded = ""; st.pendkey = ""
    st.metakey = ""
    load_nodes!(st); load_meta!(st)
end

"""Open the composer on whatever `c` is pointing at."""
function compose_action(st::BState, ctrl::Controller, it::Item, iw::Int)
    # Nothing on GitHub to say it to: the hunks of an adopted branch's `d` and
    # `p` are its checkout's, and no review can be pinned to them.
    islocal(it) && (st.status = string("nothing to C on - this is ", not_pr(it),
                                       " \u00b7 o opens it on GitHub"); return)
    (kind, target) = compose_target(st, iw)
    # Its own name, typed: `kind` says which shape `target` is, and a test of
    # `kind` narrows nothing.
    lt = target isa LineTarget ? target : nothing
    if lt !== nothing && lt.side == "LEFT" && st.mode === :pushed
        st.status = "the left side of p is the head you last saw, not the base, and a review comment names a line of the base — comment on a right-side line"
        return
    end
    suggest = ""
    (title, note, submit) = if kind === :reply
        (string("Reply · ", it.ref), "goes into this review thread",
         b -> Events.reply_review_comment(it.url, target, b))
    elseif lt !== nothing
        line = lt               # narrowed, for the closure below to capture
        # An old-side line is named as one, since its number is not the file's
        # any more and the same number on the new side is another line.
        where_ = string(line.file, ":",
                        line.start === nothing ? "" : string(line.start, "-"),
                        line.line, line.side == "LEFT" ? " (old side)" : "")
        suggest = suggestion(line.text)
        held = batch_of(st, it)
        (string("Comment on ", where_),
         string(held === nothing ? "starts a review — it stays a draft on GitHub" :
                                   string("joins the draft review (", held.n, ")"),
                ", A submits it",
                isempty(suggest) ? "" : " · ^r suggests a replacement"),
         b -> begin
             (stt, err) = Events.add_review_thread(it.url, line.file, line.line,
                                                   line.side, b;
                                                   start_line = line.start,
                                                   head = line.head)
             stt === nothing && return err
             st.batch = mkbatch(it.url, it.ref, stt.review, stt.n)
             # The lane, which outlives this session and this browser: written
             # here because this is the moment a draft comes into being, and
             # GitHub will not answer for one from anywhere but the item itself.
             draft!(it.url); st.drafts = load_drafts()
             ""
         end)
    else
        (string("Comment on ", it.ref), it.title, b -> Events.post_comment(it.url, b))
    end
    push_beside!(ctrl, st, EditorView(title, note, b -> begin
        r = submit(b)
        st.status = !isempty(r) ? r :
                    kind === :line ? string("added to the draft review (",
                                            (bh = st.batch) === nothing ? 1 : bh.n, ")") :
                    "posted"
        # A draft is not on the thread yet, so there is nothing to re-read for
        # it - and re-reading would cost the fetch and show the same page.
        isempty(r) && (touch!(it.url); kind === :line || reread!(st))
        isempty(r) ? nothing : Unsent(r)    # a failure keeps the composer open
    end; suggest = suggest))
end

"""One draft review, as the browser holds it.

`asked` is whether leaving the item has already put the question, and it is part
of the batch rather than beside it so that nothing can hold one without the
other - the pair is what makes "leave it" mean *not now* instead of *never*.
"""
mkbatch(url, ref, review, n; asked::Bool = false) =
    Batch((String(url), String(ref), String(review), Int(n), asked))

"The draft review on this item, or `nothing` - a batch belongs to one item."
batch_of(st::BState, it::Item) =
    ((b = st.batch) !== nothing && b.url == it.url) ? b : nothing

"""GitHub's suggestion block, filled with the lines it would replace.

The one toolbar button worth having. The others insert a couple of characters of
markdown anybody can type; this one is a *review action* - GitHub applies the
block as a commit - and it is unusable without the current text of the lines in
front of you, which is the part the editor cannot know on its own.

Empty when there is nothing to replace - a range of nothing but deletions -
since a suggestion that replaces nothing is only a comment.
"""
function suggestion(lines::Vector{String})
    isempty(lines) && return ""
    string("```suggestion\n", join(lines, "\n"), "\n```")
end

"""The pull request's commits as the checkout has them, oldest first, or
`nothing` - for the two pickers below, which never fetch."""
function item_commits(it::Item)
    repo = repo_path(it.repo)
    head = item_head(it)
    (repo === nothing || isempty(head)) && return nothing
    pr_commits(repo, it.repo, it.base, it.base_sha, head)
end

"""A second `d`: which of the pull request's commits to show - the whole of
it, first, then each commit oldest first, and shift-`↑`/`↓` for a run of
them, shown as the one diff from the first's parent to the last.

It opens on what the pane is showing: the run picked last time lit, or the
whole when nothing was - so `↵` alone keeps it, and a step from it is one
key. A pick the commits no longer hold (a rebase since) opens on the whole,
which is what the pane fell back to."""
function diff_picker(st::BState, ctrl::Controller, it::Item)
    has_diff(it) || (st.status = "not a pull request"; return)
    cs = item_commits(it)
    cs === nothing && (st.status = string("no commits to pick from: ",
        repo_path(it.repo) === nothing ? string("no checkout pinned for ", it.repo) :
                                         "the checkout has not got this branch yet"); return)
    opts = Tuple{Any,Any}[(string("the whole ", whole_word(it)), :whole)]
    for (sha, subj) in cs
        push!(opts, (string(first(sha, 8), "  ", subj), (sha, subj)))
    end
    sel, anchor = 1, 0
    if st.drange[1] == it.url
        ia = findfirst(c -> c[1] == st.drange[2], cs)
        ib = findfirst(c -> c[1] == st.drange[3], cs)
        (ia === nothing || ib === nothing) || (sel = ib + 1; anchor = ia + 1)
    end
    push_view!(ctrl, ChooseView(string("Diff · ", it.ref),
        string(length(cs), length(cs) == 1 ? " commit" : " commits",
               " · ⇧↑/⇧↓ picks a run of them"), opts,
        vs -> begin
            ps = filter(v -> v !== :whole, vs)
            if isempty(ps) || length(ps) != length(vs)
                st.drange = ("", "", "", "")
                st.status = string("the whole ", whole_word(it))
            else
                (a, sa), (b, _) = first(ps), last(ps)
                what = length(ps) == 1 ? string(first(a, 8), "  ", sa) :
                       string(length(ps), " commits, ", first(a, 8), "..", first(b, 8))
                st.drange = (it.url, a, b, what)
                st.status = what
            end
        end; ranged = true, selected = sel, anchor))
end

"""A second `p`: which head to compare the head now against - where you last
looked (the default), where the snooze put it away, any of the pull request's
own commits, newest first, which is the diff of what came after it, or last,
any commit or branch the checkout can name, which asks. It opens on the one
picked last time, as `d`'s does; a name typed in is not in the list, and
opens on the default."""
function pushed_picker(st::BState, ctrl::Controller, it::Item)
    has_diff(it) || (st.status = "not a pull request"; return)
    opts = Tuple{Any,Any}[]
    look = something(done_head(it.url), isempty(it.read_head) ? nothing : it.read_head, "")
    push!(opts, (isempty(look) ? "where you last looked - not marked yet" :
                 string("where you last looked  ", first(look, 8)), :look))
    sn = get_field(it.url, "snooze_head")
    sn === nothing || isempty(sn) ||
        push!(opts, (string("where the snooze put it away  ", first(sn, 8)),
                     (sn, "the snooze")))
    cs = item_commits(it)
    if cs !== nothing
        now = item_head(it)
        for (sha, subj) in Iterators.reverse(cs)
            sha == now && continue
            push!(opts, (string("after ", first(sha, 8), "  ", subj),
                         (sha, string(first(sha, 8)))))
        end
    end
    repo = repo_path(it.repo)
    repo === nothing || push!(opts, ("    another commit or branch\u2026", :other))
    sel = st.pfrom[1] == it.url ?
          something(findfirst(o -> o[2] == (st.pfrom[2], st.pfrom[3]), opts), 1) : 1
    push_view!(ctrl, ChooseView(string("Pushed since · ", it.ref),
        cs === nothing ? "the commits need a checkout of this branch" :
                         "what the head now changes, from one of these", opts,
        v -> begin
            if v === :other
                push_view!(ctrl, PromptView(string("Pushed since · ", it.ref),
                    "a commit, branch or tag the checkout has",
                    b -> pick_pfrom!(st, it, something(repo), String(strip(b)))))
            elseif v === :look
                st.pfrom = ("", "", "")
                st.status = "since you last looked"
            else
                st.pfrom = (it.url, v[1], v[2])
                st.status = string("since ", v[2])
            end
        end; selected = sel))
end

"""Compare what was pushed from `rev`, as the checkout resolves it - the
pull request's remote's branch of that name before a local one, since a local
`master` is whatever it was when you last pulled - and say so. Resolved here,
once, so the key the load is held under is a commit, not a name that moves.
Never fetches: a branch the checkout has not heard of is a sentence."""
function pick_pfrom!(st::BState, it::Item, repo::AbstractString, rev::AbstractString)
    # A leading dash is an option to git, not a name of anything.
    (isempty(rev) || startswith(rev, "-")) &&
        (st.status = string("not a commit or branch: ", rev); return)
    rem = remote_for(repo, it.repo)
    for cand in (string(rem, "/", rev), rev)
        sha = try
            String(strip(git(repo, "rev-parse", "--verify", "--quiet",
                             string(cand, "^{commit}"))))
        catch
            ""
        end
        isempty(sha) && continue
        st.pfrom = (it.url, sha, cand)
        st.status = string("since ", cand)
        return
    end
    st.status = string("no commit or branch ", rev, " in ", repo)
end

"""What `A` asks GitHub about the draft before it offers to send it:
`review_state` with no cache, as a hook so the suite can answer instead."""
const REVIEW_ASK = Ref{Any}(url -> Events.review_state(url; ttl = 0.0))

"""Submit a review: pick the verdict, then write the note.

Numbered, the same as the views and snooze, since it is the same list every
time: the three verdicts, each with a note to write, then the two that go at
once with none - an approval, and the held draft sent as a comment review, its
line comments being the review - and last the way out of a draft. The second
of those and the last exist only over a draft, so they come after the standing
four: `5` is always the draft sent, or nothing.

The draft's count is asked of GitHub as the question is put (`REVIEW_ASK`),
not read off the session: a draft found on the item carried no count of its
own and the question said `0 comments` of five, and a comment made on
github.com moved nothing here. One request, and only over a draft. A draft
GitHub no longer has - sent or thrown away from somewhere else - is let go
of here, and the question is the one for an item with none.
"""
function review_action(st::BState, ctrl::Controller, it::Item)
    it.is_pr || (st.status = "not a pull request"; return)
    held = batch_of(st, it)
    if held !== nothing
        s = try
            REVIEW_ASK[](it.url)
        catch
            nothing                 # no answer: the count last known stands
        end
        if s !== nothing && isempty(s.review)
            st.batch = nothing; undraft!(it.url); st.drafts = load_drafts()
            st.status = string("the draft on ", it.ref, " is gone — sent or thrown away elsewhere, and nothing here brings it back")
            held = nothing
        elseif s !== nothing
            held = mkbatch(it.url, it.ref, s.review, s.n)
            st.batch = held
        end
    end
    comments = held === nothing ? "" :
        string(held.n, held.n == 1 ? " comment" : " comments")
    opts = [("approve, with a note", "APPROVE"),
            ("request changes, with a note", "REQUEST_CHANGES"),
            ("comment, with a note", "COMMENT"),
            ("approve as it is, no note", "APPROVE_NOW")]
    held === nothing ||
        push!(opts, (string("send the draft as it stands: ", comments, ", no note"), "SEND_NOW"),
                    (string("throw the draft away, ", comments, " with it"), "DISCARD"))
    push_view!(ctrl, ChooseView(
        string("Review ", it.ref),
        held === nothing ? it.title :
            string("a draft with ", comments, " is waiting on it; every verdict sends it"),
        opts, ev -> begin
        if ev == "DISCARD"
            # Asked again, in a box of its own: the draft is the one thing in
            # this list that cannot be got back, and `6` is one key from `5`.
            # Any key but `y` keeps it, and the question A put is gone with
            # the box - A asks it again.
            push_view!(ctrl, ConfirmView(
                string("Throw away the draft on ", it.ref),
                string(comments, " go with it, and nothing brings them back"),
                () -> begin
                    r = Events.discard_pending(it.url, held.review)
                    st.status = isempty(r) ?
                        string("threw the draft on ", it.ref, " away, ", comments, " with it") : r
                    isempty(r) && (st.batch = nothing; undraft!(it.url); st.drafts = load_drafts())
                end; hint = "y throws it away \u00b7 any other key keeps it"))
            return
        end
        # No composer: what the composer's `^s` would have sent, with nothing
        # written in it.
        ev == "APPROVE_NOW" && (send_review!(st, it, held, "APPROVE", ""); return)
        ev == "SEND_NOW" && (send_review!(st, it, held, "COMMENT", ""); return)
        # Beside the diff, the same as `c` and `M`: a review body is written
        # about the commits it lands, and the verdict picker in front of it is
        # a question rather than a page to write on.
        # GitHub wants words on a request for changes or a comment review only
        # when the review has nothing else in it: the line comments of a
        # draft are the review, and a covering note over them is optional,
        # as it is on github.com. The draft is the test, not the count; a
        # draft that really is empty is refused by GitHub, and the refusal
        # keeps the composer open to write in.
        optional = ev == "APPROVE" || held !== nothing
        push_beside!(ctrl, st, EditorView(
            string(replace(lowercase(ev), "_" => " "), " · ", it.ref),
            optional ? string("a note is optional; ^s sends ",
                              held === nothing ? "the approval" :
                                  string("the draft and its ", comments)) :
                       "GitHub wants a note with this verdict",
            b -> begin
                r = send_review!(st, it, held, ev, b)
                isempty(r) ? nothing : Unsent(r)    # a failure keeps the composer open
            end; allow_empty = optional))
    end; numbered = true, filter = false))
end

"""Send one review with verdict `ev` and body `b`, and say so: `""` when it
landed, else GitHub's refusal, which is the status too."""
function send_review!(st::BState, it::Item, held, ev::AbstractString, b::AbstractString)
    # The draft is the review once there is one: submitting a second one beside
    # it would leave the comments unsent and unmentioned.
    r = held === nothing ? Events.submit_review(it.url, ev, b) :
                           Events.submit_pending(it.url, held.review, ev, b)
    st.status = isempty(r) ?
        string("sent the review: ", replace(lowercase(ev), "_" => " "),
               held === nothing ? "" :
               string(", ", held.n, held.n == 1 ? " comment" : " comments", " with it")) : r
    isempty(r) && (touch!(it.url); st.batch = nothing;
                   undraft!(it.url); st.drafts = load_drafts();
                   reread!(st))
    r
end

"""What GitHub says about whether this can be merged, as one phrase.

`mergeStateStatus` is the field that knows, and it knows more than `mergeable`
does: a pull request with no conflicts is still `BLOCKED` while a required
review is missing and `BEHIND` while the base has moved under it. Saying it in
the composer is the point - the alternative is finding out from a refusal after
the message has been written.

`UNKNOWN` is GitHub still computing the merge, which it does lazily on being
asked; `mergeable` is the second opinion to fall back on and is usually further
along by then.
"""
function merge_note(ms)
    ms.draft && return "a draft — GitHub will refuse to merge it"
    # Ahead of the rest, which GitHub answers as if it were alone: the bottom
    # of a stack is `CLEAN`, and still refused on its own.
    ms.stack && return "via stack"
    ms.status == "CLEAN" && return "clean"
    ms.status == "HAS_HOOKS" && return "clean, with hooks on the base branch"
    ms.status == "BEHIND" && return string("behind ", ms.base)
    ms.status == "BLOCKED" && return blocked_line(ms)
    ms.status == "DIRTY" && return string("conflicts with ", ms.base)
    # Mergeable with checks failing that are not required: the checks row is
    # a line up and says which, so the failing is not said twice.
    ms.status == "UNSTABLE" && return "mergeable"
    ms.mergeable == "CONFLICTING" && return string("conflicts with ", ms.base)
    ms.mergeable == "MERGEABLE" && return "mergeable"
    "computing"                 # GitHub's, lazily, on being asked; ask again
end

"""What could be holding up a `BLOCKED` pull request, as far as can be seen:
every reason there is a sign of, since GitHub says `BLOCKED` and not which.

Changes requested, a review required, required checks failing or not yet
finished, and unresolved conversations - those unless a ruleset says they
need not be resolved, since under classic branch protection, whose setting
cannot be read, they may well be the reason (libuv's are). Empty when none
of them is there: something this cannot see, which `blocked_line` says.
"""
function blocked_why(ms)
    why = String[]
    ms.review == "CHANGES_REQUESTED" && push!(why, "changes requested")
    ms.review == "REVIEW_REQUIRED" && push!(why, "a review is required")
    plural(n, one) = string(n, " ", one, n == 1 ? "" : "s")
    ms.checks_failing > 0 && push!(why, string(plural(ms.checks_failing, "required check"), " failing"))
    ms.checks_waiting > 0 && push!(why, string(plural(ms.checks_waiting, "required check"), " not finished"))
    ms.unresolved > 0 && ms.threads_rule != "no" &&
        push!(why, plural(ms.unresolved, "unresolved conversation"))
    why
end

"""`blocked_why` as the pane's one row: the reasons in a list, or that none
is to be seen."""
function blocked_line(ms)
    why = blocked_why(ms)
    isempty(why) ? "blocked — by nothing this can see" : string("blocked — ", join(why, ", "))
end

"""`blocked_why` for the merge composer and its question, where there is room:
one reason on the line, several as a list - since GitHub does not say which,
and any of them could be - and none as what was looked at and found clear."""
function blocked_reason(ms)
    why = blocked_why(ms)
    # Not a puzzle as often as it looks: GitHub works the state out lazily,
    # and the first answer after a while unasked is a stale `BLOCKED` that
    # the next one, a moment later, calls `CLEAN` (JuliaLang/julia, nine of
    # them at once, 2026-12-08).
    isempty(why) && return "blocked — but reviews, required checks and conversations all " *
                           "look clear, so GitHub may not have caught up; ask again"
    length(why) == 1 && return string("blocked — ", why[1])
    string("blocked — GitHub does not say which of these:", join(string.("\n  • ", why)))
end

"""The same answer as `merge_note`, as a sentence, for the merge composer and
the question after it.

`merge_note` is a word for the pane's `mergeable` row, where the label says
what the word is about. Under a title that says "Merge", "clean" was a word
with no question in front of it - clean of what - so here each answer says
what it is about, and what is in the way when something is.
"""
function merge_reason(ms)
    ms.draft && return "a draft — GitHub will refuse to merge it"
    ms.stack && return "in a stack — GitHub merges it only through the stack, on github.com"
    ms.status == "CLEAN" &&
        return "ready to merge — no conflicts, and the required checks and reviews pass"
    ms.status == "HAS_HOOKS" &&
        return "ready to merge — no conflicts, checks pass, and the base branch has hooks"
    ms.status == "BEHIND" &&
        return string("behind ", ms.base, " — it has to be brought up to date first")
    ms.status == "BLOCKED" && return blocked_reason(ms)
    ms.status == "DIRTY" && return string("conflicts with ", ms.base, " — resolve them first")
    ms.status == "UNSTABLE" &&
        return "mergeable — no conflicts, but checks that are not required are failing"
    ms.mergeable == "CONFLICTING" && return string("conflicts with ", ms.base, " — resolve them first")
    ms.mergeable == "MERGEABLE" && return "mergeable — no conflicts"
    "GitHub is still working out whether it can be merged"
end

"""The message for one operation, as one buffer: headline, blank line, body.

A commit message is one thing to write and GitHub stores it as two, which is
its API's shape rather than anybody's idea of writing one. Splitting at the
first blank line on the way back out is what git itself does with the same text.
"""
function merge_message(ms, method::AbstractString)
    (h, b) = get(ms.text, method, ("", ""))
    isempty(strip(b)) ? String(h) : string(h, "\n\n", b)
end

"""The two halves back: everything up to the first blank line, then the rest.

An empty answer for a rebase, which has neither - `merge_pr` sends nothing at
all for one, and this is only ever asked what the composer is holding.
"""
function merge_split(text::AbstractString)
    t = strip(String(text))
    isempty(t) && return ("", "")
    i = findfirst("\n\n", t)
    i === nothing ? (t, "") : (strip(t[1:first(i) - 1]), strip(t[last(i) + 1:end]))
end

"""Merge it, on the message GitHub itself would have written.

`M`, and the last key of the loop the rest of this file is: `c` remarks, `A`
decides, `L` files, and this is the one thing a review that ends in "yes" still
had to be finished on github.com for.

The composer opens on the operation this program prefers - squash where the
repository allows it, then merge, then rebase - which is *not* the repository's
default, because a repository has none to be. See `Events.merge_state`. `^x`
changes it, which is the whole of the choice: there is no picker in front of
this, because the message and the operation that decides it belong on one
screen rather than on two.

`^s` asks once before it lands. Everything else here that writes is a comment,
a verdict or a label - each of them answerable with another one - and this is
the only key in the program whose mistake is somebody else's repository. The
question is not in front of the composer, it is behind it: what it can say is
"squash and merge, 3 commits into master", and none of that is known until the
message is written.
"""
function merge_action(st::BState, ctrl::Controller, it::Item)
    it.is_pr || (st.status = "not a pull request"; return)
    ms = try
        Events.merge_state(it.url)
    catch e
        st.status = string("could not read the merge state: ",
                           first(sprint(showerror, e), 120))
        return
    end
    ms === nothing && (st.status = "not a pull request"; return)
    # Said rather than attempted. All three are things GitHub would refuse, and
    # a refusal arrives after the message has been written rather than instead
    # of writing it.
    ms.state == "MERGED" && (st.status = string(it.ref, " is already merged"); return)
    ms.state == "CLOSED" && (st.status = string(it.ref, " is closed"); return)
    isempty(ms.methods) &&
        (st.status = string(it.repo, " allows no way to merge this"); return)
    # A pull request in a stack is one GitHub refuses to merge on its own,
    # whatever the message: it is merged through the stack, on github.com. The
    # composer opens all the same, on the message GitHub would write, since
    # that is worth having over there - see `merge_compose`.
    merge_compose(st, ctrl, it, ms, first(ms.methods))
end

"""Open the merge composer on one operation, with `text` already in it.

Its own function because it is opened from two places and both are the same
screen: `M` opens it, and declining the question at the end puts it back with
what was written still in it. `^x` is not one of them - it swaps the buffer and
the note in place, so that changing the operation is not a new box appearing
over the old one.
"""
function merge_compose(st::BState, ctrl::Controller, it::Item, ms,
                       method::AbstractString, text::Union{Nothing,AbstractString} = nothing)
    # A `Ref` and not a closed-over binding: `^x` rewrites it from inside the
    # view, and the submit that runs afterwards has to read what `^x` left
    # rather than what this call was opened on.
    cur = Ref(String(method))
    # In a stack `^s` copies the message rather than sending a merge GitHub
    # will refuse: the stack is merged on github.com, and pasted there.
    send = ms.stack ?
        b -> (clip(ctrl.term, b);
              st.status = "copied the message · merge it via its stack on GitHub";
              nothing) :
        b -> merge_confirm(st, ctrl, it, ms, cur[], b)
    au = merge_who(it, ms)
    ev = EditorView(string("Merge ", it.ref), merge_head(ms, cur[], it.labels, au), send;
                    initial = text === nothing ? merge_message(ms, cur[]) : String(text),
                    # A rebase writes no message, so there is nothing for `^s`
                    # to refuse to send. Everything else needs its headline.
                    allow_empty = cur[] == "REBASE",
                    # The text is a commit message, and the name is how an
                    # editor is told so: vim picks `gitcommit` by basename.
                    filename = "MERGE_MSG", reflow = true,
                    cycle = length(ms.methods) == 1 ? nothing :
                            (v, dir) -> merge_cycle!(v, ctrl, ms, cur, dir, it.labels, au))
    push_beside!(ctrl, st, ev)
end

"""The line above the message: what is about to happen, and whether it can.

Its own function rather than a closure over the composer, because `^x` has to
rewrite it: a note still naming the operation the buffer no longer holds is the
one thing on that screen that could send the wrong merge.

`^x:` names where the next press goes rather than saying that `^x` cycles - the
hint under the box already says that, and which operation is one press away is
the thing worth knowing twice.

Three rows: the operation, then whether GitHub will take it
(`merge_reason`), then whose name goes on it. In a stack the second says that,
and what `^s` does instead of merging.

A row, not a string: the operation is the one word on the line that `^x`
changes and `^s` acts on, so it is bold, and it is the only word that is - the
hint after `^x:` is where the next press goes, not where this one is. A
`don't squash` label is the item's own warning, `merge_squash_warning`, and
sits after the operation it is about.

Under it, who the commit will say wrote it, which changes with the operation
and so is rewritten with it: `merge_author_line`.
"""
merge_head(ms, method::AbstractString, labels::AbstractVector = String[],
           au = Dict{String,Vector{Events.MergeAuthor}}()) =
    TermInput.notetext([merge_line(ms, method, labels),
                        ms.stack ? string(merge_reason(ms), " · ^s copies this to paste there") :
                                   merge_reason(ms),
                        merge_author_line(au, method)])

merge_line(ms, method::AbstractString, labels::AbstractVector) =
    rowcat(faced(Events.merge_label(method), THEME.bold),
           merge_squash_warning(method, labels),
           " · ", merge_lands(ms, method),
           method == "REBASE" ? " · no message to write" : "",
           length(ms.methods) == 1 ? "" :
           string(" · ^x: ", Events.merge_label(nextmethod(ms, method, 1))))

"""Who the commit will say wrote it, as `Events.merge_authors` found out, or
`nothing` - an empty row - where it could not: a merge is not held up by not
knowing whose name goes on it, and asking is not worth a refusal of its own."""
merge_who(it::Item, ms) =
    try
        Events.merge_authors(it.url, ms)
    catch e
        e isa InterruptException && rethrow()
        Dict{String,Vector{Events.MergeAuthor}}()
    end

"""`author    Name <email>`, for the operation about to happen: a label and
its value, the way every row under the question at the end is laid out.

A rebase writes no commit of its own, so its line is the authors the commits
already have. An email that is only a guess says so - `probably` - because the
one GitHub will use is the account's primary, and a guess at it is not it;
and one that is not known at all is left off rather than invented.
"""
function merge_author_line(au, method::AbstractString)
    as = get(au, method, Events.MergeAuthor[])
    isempty(as) && return ""
    one(a) = isempty(a.email) ? a.name :
             string(a.name, a.sure ? " <" : ", probably <", a.email, ">")
    method == "REBASE" || return noterow("author", one(as[1]))
    noterow(length(as) == 1 ? "author" : "authors",
            string(join(one.(first(as, 2)), ", "),
                   length(as) > 2 ? string(" and ", length(as) - 2, " more") : "",
                   ", as committed"))
end

"""Is one of `labels` the author asking that the commits be kept as they are?

`don't squash` on JuliaLang/julia, matched loosely - case, the apostrophe's
spelling, and "do not" - because the label is a sentence somebody typed into a
settings page, and a repository that spells it differently means the same thing.
"""
nosquash_label(labels::AbstractVector) =
    any(labels) do l
        t = replace(lowercase(String(l)), "\u2019" => "'", "do not" => "don't")
        occursin("don't squash", t)
    end

"""The warning after the operation when the item is labelled `don't squash`:
loud while squashing, since that is the mistake the label exists to stop, and
quiet once the operation is one it does not object to - the label is still
worth seeing then, as the reason the operation is not the usual one. Empty when
there is no such label, so the row around it reads as if this were not there.
"""
merge_squash_warning(method::AbstractString, labels::AbstractVector) =
    nosquash_label(labels) ?
        faced(" · labelled don't squash",
              method == "SQUASH" ? THEME.blocked : THEME.dim) : ""

"""What lands where, which the composer and the question before the merge both
say - in the same words, since they are two views of the one sentence.

Onto rather than into for a rebase: it is the one operation that makes no commit
on the base branch, it writes these ones onto its tip.
"""
merge_lands(ms, method::AbstractString) =
    string(ms.commits, ms.commits == 1 ? " commit " : " commits ",
           method == "REBASE" ? "onto " : "into ", ms.base)

"The operation after this one, wrapping - `ms.methods` is already in our order."
function nextmethod(ms, method::AbstractString, dir::Int)
    i = something(findfirst(==(method), ms.methods), 1)
    ms.methods[mod1(i + dir, length(ms.methods))]
end

"""`^x`: the next operation, and the message rewritten for it.

Silently when the message is still the one this program put there, and after a
question when it is not. That is the same rule `esc` follows in a composer, and
for the same reason: words that were typed exist in this buffer and in no other
place, and swapping the operation replaces every one of them.

Declining leaves the operation alone as well as the words. "No" to a question
raised by `^x` is no to the whole of what `^x` was going to do - changing the
operation and keeping a squash headline on a merge commit would be a third
outcome nobody asked for.

One direction, because one key is one direction. Three operations is at most two
presses to any of them, and the two repos this is used on daily allow two.
"""
function merge_cycle!(v::EditorView, ctrl::Controller, ms, cur::Ref{String}, dir::Int,
                      labels::AbstractVector = String[],
                      au = Dict{String,Vector{Events.MergeAuthor}}())
    nxt = nextmethod(ms, cur[], dir)
    swap = () -> begin
        settext!(v.buf, merge_message(ms, nxt))
        v.allow_empty = nxt == "REBASE"
        cur[] = nxt
        # The note goes with the buffer. It is the only thing on this screen
        # that says which merge `^s` sends, so leaving it behind would leave the
        # composer telling the truth about the message and lying about the
        # operation.
        v.note = merge_head(ms, nxt, labels, au)
        v.status = string("now: ", Events.merge_label(nxt))
    end
    if strip(text(v)) == strip(merge_message(ms, cur[]))
        swap()
        return
    end
    push_view!(ctrl, ConfirmView("Change the operation?",
        [string("to ", Events.merge_label(nxt)),
         "what you have written is replaced by GitHub's message for it"],
        ["yY" => swap];
        hint = "y replaces it · any other key keeps what you wrote"))
end

"""The one question this program asks before it changes somebody else's repo.

Behind the composer rather than in front of it, because what makes it worth
asking - the operation, the number of commits, the branch they land on - is not
settled until the message is. Declining puts the composer back with the words
still in it: a question that cost you what you had written would be a worse
mistake than the one it is guarding against.
"""
function merge_confirm(st::BState, ctrl::Controller, it::Item, ms,
                       method::AbstractString, body::AbstractString)
    (head, rest) = merge_split(body)
    push_view!(ctrl, ConfirmView(string("Merge ", it.ref, "?"),
        # Two paragraphs: what happens and whether GitHub will take it, then
        # what the commit will say. The headline only - the body was on the
        # screen this one replaced, and repeating it would be a box the length
        # of the message asking about the one line that names it - but all of
        # the headline, wrapped under its label: cut at a width, it was cut
        # in the middle of the words being agreed to.
        [[rowcat(faced(Events.merge_label(method), THEME.bold),
                 merge_squash_warning(method, it.labels), " · ", merge_lands(ms, method)),
          merge_reason(ms)],
         [merge_author_line(merge_who(it, ms), method),
          method == "REBASE" ? noterow("message", "none; the commits are replayed as they were written") :
                               noterow("headline", replace(head, r"\s*\n\s*" => " "))]],
        ["yY" => () -> merge_now!(st, ctrl, it, ms, method, body),
         # The composer, back with what was in it. Not a new one: this is the
         # box that was open a keystroke ago and the words in it are the same
         # words.
         "\e" => () -> merge_compose(st, ctrl, it, ms, method, body)];
        hint = "y merges it · esc goes back to the message · any other key cancels"))
end

"""Send it, and make the row say so without waiting for a refresh.

`merged_by` is set to you deliberately: it is what `mergedbyme` reads, and the
metadata pane says "you merged it" on the state row. A merge you pressed the
button for is not news to you.
"""
function merge_now!(st::BState, ctrl::Controller, it::Item, ms, method::AbstractString,
                    text::AbstractString)
    (head, body) = merge_split(text)
    r = Events.merge_pr(it.url, ms.id, method, head, body, ms.oid)
    if !isempty(r)
        st.status = r
        merge_failed(st, ctrl, it, ms, method, text, r)
        return
    end
    touch!(it.url)
    replace_item!(st, with(it; state = "MERGED", merged_by = login()))
    reread!(st)
    # Not the operation's own name with a "d" on it: two of the three are
    # phrases rather than verbs, and "create a merge commitd" was what that got.
    st.status = string("merged ", it.ref, " · ", Events.merge_label(method),
                       " · x archives it")
end

"""A merge GitHub refused, and the message that was written for it.

The message exists nowhere else, so a refusal does not cost it: `r` puts the
composer back with it, to change what was refused - another operation, a
headline - and send again, and `y` copies it, as `y` copies everywhere, for
when the fix is on github.com and the message is wanted there.
"""
merge_failed(st::BState, ctrl::Controller, it::Item, ms, method::AbstractString,
             text::AbstractString, why::AbstractString) =
    push_view!(ctrl, ConfirmView(string("Could not merge ", it.ref),
        [why, "the message is kept until this closes"],
        ["rR" => () -> merge_compose(st, ctrl, it, ms, method, text),
         "yY" => () -> (clip(ctrl.term, text); st.status = "copied the message")];
        hint = "r back to the message · y copies it · any other key drops it"))

"""Pick a view, or write down the one you are in.

A list rather than a key each: a binding apiece would be bindings nobody
remembers, and the next view added would have nowhere to go. A menu, with
no query: a digit picks one and the arrows reach the rest.

The last entry is the way *out* of the list of names - the current filter,
written as the TOML that would name it, for pasting into `data/config.toml`.
The browser does not write that file.
"""
function view_action(st::BState, ctrl::Controller)
    vs = try
        views()
    catch e
        st.status = string("could not read the views: ", first(sprint(showerror, e), 80))
        return
    end
    opts = Tuple{String,Any}[(n, d) for (n, d) in vs]
    push!(opts, ("\u2026 write this filter down as a view", :save))
    # Numbered, alone among the pickers: the built-in views are the same eight in
    # the same order every time, so they are reached by memory rather than by
    # reading, and arrow-and-return is the slow way to press something you
    # already know the position of. With no query, nothing a digit could
    # have narrowed by is lost to it.
    push_view!(ctrl, ChooseView("Views", "\u21b5 applies one \u00b7 ` goes back", opts,
        v -> begin
            if v === :save
                push_view!(ctrl, PromptView(
                    "Name this view",
                    "prints the TOML to paste into data/config.toml - this program " *
                    "does not write that file",
                    n -> begin
                        # Copied rather than printed: it is several lines of
                        # TOML and the status is one row, and pasting is the
                        # whole of what anybody wants to do with it. The same
                        # OSC 52 `y` uses, so whatever works for one works here.
                        t = view_toml(st.filters, st.sort, n)
                        clip(ctrl.term, t)
                        st.status = string("copied [views.", repr(n),
                                           "] \u00b7 paste it into data/config.toml")
                    end))
            else
                st.status = string("view: ", apply_view!(st, v))
            end
        end; numbered = true, filter = false))
end

"""The draft review being held, as a line to show and a key to answer with.

Both questions that have to mention a draft - walking off its item, and leaving
the program - ask it through this, so the sentence and the key are the same in
each and `A` means what it means everywhere else in this program.

`nothing` when there is no draft, and equally when the draft belongs to an item
this dashboard is not carrying: prompting about the wrong one would offer to
submit a review to a pull request nobody was writing about.
"""
function draft_answer(st::BState, ctrl::Controller)
    b = st.batch
    b === nothing && return nothing
    i = findfirst(x -> x.url == b.url, st.all)
    i === nothing && return nothing
    it = st.all[i]
    (string(b.n, b.n == 1 ? " comment is" : " comments are",
            " written and not sent on ", b.ref),
     "A" => () -> (review_action(st, ctrl, it); :ok))
end

"""Ask about a draft the cursor has just walked away from.

A draft review is durable - it is on GitHub, and quitting does not lose it - but
it is also invisible from anywhere except the pull request it belongs to, which
is exactly how five careful comments end up never being sent. So leaving the
item it belongs to asks once, and any key but `A` leaves it where it is: the
draft stays on the footer and in the metadata pane, `A` still sends it from the
item it belongs to, and going back to that item arms the question again.

Asked once and dismissed is asked, which is why the mark goes on here rather
than in an answer - there is no answer for "not now", only the absence of one.
Leaving the program asks its own question and asks it every time; see
`quit_prompt!`, which is where this one used to be answered a second time and
never let go.

Returns true when it asked.
"""
function batch_prompt!(st::BState, ctrl::Controller, leaving::AbstractString)
    b = st.batch
    b === nothing && return false
    b.url == leaving && return false
    get(b, :asked, false) && return false
    a = draft_answer(st, ctrl)
    a === nothing && return false
    note, submit = a
    # `Esc` puts the cursor back on the item the draft belongs to, and re-arms
    # the question with it: the move is what raised this, so the key that means
    # "no" everywhere else in this program has to be able to take the move back
    # as well as leave the draft alone. Without it the only way to stay was to
    # dismiss the box and walk back by hand, past the item you had just left.
    #
    # It goes through `select_item!` rather than restoring `st.sel`, because the
    # row may not be in the list any more: the filter can have moved under it,
    # and being unable to see the item you are being asked about is exactly the
    # case that one is for.
    back = "\e" => () -> begin
        i = findfirst(x -> x.url == b.url, st.all)
        if i !== nothing
            # It writes its own "went to …" and answers with a *failure*, so
            # only a non-empty return is worth putting on the footer.
            r = select_item!(st, st.all[i])
            isempty(r) || (st.status = r)
        end
        st.batch = mkbatch(b.url, b.ref, b.review, b.n)
    end
    # The title says what this is about and the row says the whole of it - the
    # same sentence the quit question uses, ref and all, rather than a shorter
    # one that reads differently in the two places it can appear.
    push_view!(ctrl, ConfirmView("Draft review", note, [submit, back];
                                 hint = "A submits it now \u00b7 esc goes back to it \u00b7 " *
                                        "any other key keeps it as a draft"))
    st.batch = mkbatch(b.url, b.ref, b.review, b.n; asked = true)
    true
end

"""Take back the newest local action, and say what it was.

Reports rather than throwing: an undo that fails over the frame would take the
browser down for the sake of a line in `local.toml`.
"""
function undo!(st::BState)
    isempty(st.undos) && return "nothing to undo"
    u = pop!(st.undos)
    try
        was = Pair{String,Any}[k => get_field(u.url, k) for k in u.keys]
        u.undo()
        push!(st.redos, Redo(u, was))
        # Every axis is membership in something an undo can put back, so the
        # list is rebuilt rather than asked whether it cares.
        refilter!(st)
        # And the cursor goes back to the row, when the list has it: the action
        # moved the row away - out of the list, or down it - and the cursor
        # stayed, so the two are apart by the time `z` is pressed. A row the
        # undo took *out* again (undoing an unarchive) is left alone: that is
        # not a thing to go and look at, and the filter is not cleared for it.
        i = isempty(u.url) ? nothing : findfirst(x -> x.url == u.url, st.items)
        i === nothing || (st.sel = i)
        string("undid: ", u.what)
    catch e
        string("could not undo ", u.what, ": ", first(sprint(showerror, e), 80))
    end
end

"""Record a local action's undo. The one way onto the stack, because a new
action is also the end of what `Z` can redo: the redo stack is a road back to
a state, and an action taken since has made another."""
function push_undo!(st::BState, u::Undo)
    push!(st.undos, u)
    empty!(st.redos)
    u
end

"""`Z`: do again what `z` last took back, and say what it was.

The action's own side of it first - the bell silenced again, the row added
again - and then its fields, as they stood before the undo, since the side
may write through `set_fields`, which stamps `touched` on the way past. It
goes back on the undo stack as it was, so `z` takes it back again.
"""
function redo!(st::BState)
    isempty(st.redos) && return "nothing to redo"
    r = pop!(st.redos)
    u = r.u
    try
        u.redo()
        isempty(r.was) || set_blocks!([u.url => r.was])
        push!(st.undos, u)
        refilter!(st)
        i = isempty(u.url) ? nothing : findfirst(x -> x.url == u.url, st.items)
        i === nothing || (st.sel = i)
        string("redid: ", u.what)
    catch e
        string("could not redo ", u.what, ": ", first(sprint(showerror, e), 80))
    end
end

"""Put work away, or take it back out. `x` toggles.

Done, rejected or merged work should be able to leave without being deleted:
the note and everything else written about it stay in `local.toml`, and the
`filed` box is where it can still be found.

**It is a mark, and it is done.** Filing stamps `archived` and `done` both, so
an archived item is a read one in every way but one: a read item that moves
comes back into the base on its own, and a filed one that moves is unread but
comes back only when the `filed` box is on. That one difference is what the
mark is for - it is what lets the backlog leave out what you gave up on. A
snooze is a wake *time* and has nothing to say about never.

It closes the loop for an adopted branch especially. A merged pull request
leaves the active lanes on its own once GitHub says so; a local branch that came
to nothing has no other way out.
"""
function archive!(st::BState, it::Item, at::DateTime)
    was = haskey(st.archived, it.url)
    prev = get_field(it.url, "archived")
    prevtouch = touched_at(it.url)
    prevread = mark_at(it.url, "done")       # raw: an undo puts back what was said
    woke = !was && woken_by(it.url, st.wakes, at)
    prevsnooze = woke ? get_field(it.url, "snooze") : nothing
    prevlast = woke ? get_field(it.url, "last_snooze") : nothing
    if was
        set_archived(it.url, nothing)
    else
        set_archived(it.url, stamp(at))
        set_touched(it.url, stamp(at))
        # Read up to the last movement on record, not up to now: that is read
        # by definition and GitHub's time by construction. See `moved_of`.
        # A snooze that has run out goes with it, or the stamp - under the
        # wake - would leave the filed row unread; see `woken_by`.
        set_done(it.url, something(moved_of(it), stamp(at)))
        woke && set_fields(it.url, end_snooze(st.wakes[it.url]), at)
    end
    # The agent's bell goes with the stamp, as the woken snooze does.
    rang = was ? String[] : agent_seen!(it.url)
    push_undo!(st, Undo(string(was ? "unarchive " : "archive ", it.ref), it.url, () -> begin
        set_archived(it.url, prev)
        woke && set_fields(it.url, ["snooze" => prevsnooze, "last_snooze" => prevlast])
        set_touched(it.url, prevtouch)
        set_done(it.url, prevread)
        agent_ring!(rang)
    end; keys = ["archived", "snooze", "last_snooze", "touched", "done"],
         redo = () -> (was || agent_seen!(it.url); nothing)))
    refilter!(st)
    was ? string("back out: ", it.ref) : string("archived ", it.ref)
end

"""Is this item over, as far as GitHub is concerned?

`state` is empty on a `facts.json` written before the lanes were asked for it,
which reads as "not known to be closed" rather than as closed - the wrong way
round would have called the whole dashboard finished after an upgrade.
"""
isdone(it::Item) = it.state == "CLOSED" || it.state == "MERGED"

"""Merged by you: the one ending that is not news.

A merge somebody else did is news - they finished your work, or finished with
it - and the `why` row says so, `unread: merged`. When you pushed the button
yourself there is nothing to be told, and the pane's `state` row says whose
the merge was instead.

Empty for a `facts.json` written before the field was asked for, and for every
open item, which reads as "not known to have been merged by you" - the wrong way
round would have called half the dashboard yours after an upgrade.

An adopted local branch has no record of this at all: `merged_here` says the
work landed and says nothing about who pushed it, which would want the merge
commit's committer.
"""
mergedbyme(it::Item) = it.state == "MERGED" && !isempty(it.merged_by) &&
                       it.merged_by == login()

"""Ask how long for, then snooze.

`s` used to set `on-change` and say nothing. "Until it moves" is what `e` does
- a snooze is a wake *time* beside the wake table, not a hold against it - so
the menu is the spans and a date, and the one thing to decide is how long.
The item comes back at the time, or the moment it moves, whichever is first.

The current value leads the note, because the common case for pressing this
twice is wanting to know what it is already set to.
"""
function snooze_action(st::BState, ctrl::Controller, it::Item, at::DateTime)
    cur = get(st.wakes, it.url, nothing)
    opts = Tuple{String,Any}[
        ("1 day",                         "1d"),
        ("3 days",                        "3d"),
        ("1 week",                        "1w"),
        ("2 weeks",                       "2w"),
        ("1 month",                       "1mo"),
        ("3 months",                      "3mo"),
        ("a span or a date\u2026",         :ask)]
    # Only offered when there is something to clear, and at the *end* rather
    # than the front, which is where it used to be. Numbering the rows is what
    # moved it: a row that comes and goes at the top shifts every key below it,
    # so "3 days" would be `2` on an item with no snooze and `3` on one that has
    # got one - which is the whole of what a number is for, gone. Last, the
    # seven standing options keep their keys and clearing takes the one that
    # only exists when there is something to clear.
    cur === nothing || push!(opts, ("off \u2014 wake it now", nothing))
    # Numbered, the same as the views and for the same reason: it is the same
    # list in the same order every time, so it is reached by memory rather than
    # by reading. And a menu, with no query: a digit picks, and nothing
    # narrows, so `2` is the second row and never the start of a `3 days`
    # typed to find it.
    push_view!(ctrl, ChooseView(string("Snooze ", it.ref),
        cur === nothing ? it.title : string("wakes ", when_str(cur)), opts,
        v -> v === :ask ?
            push_view!(ctrl, PromptView(string("Snooze ", it.ref),
                "a span like 3d, 2w, 6mo, 1y - or a date like 2026-09-15",
                b -> (st.status = apply_snooze!(st, it, strip(b), at)))) :
            (st.status = apply_snooze!(st, it, v, at)); numbered = true, filter = false))
end

"""Write one snooze, with its undo. `nothing`, or an empty string, clears.

Written *resolved*: a span becomes the moment it ends, so the file says when
and nothing has to remember when it was set. Rejected here rather than
written: a value with no wake time in it is not a snooze - "until it moves" is
`e`, and "forever" is `x` - and a bad one used to look like it had worked and
quietly do nothing.
"""
function apply_snooze!(st::BState, it::Item, v, at::DateTime)
    val = (v === nothing || (v isa AbstractString && isempty(v))) ? nothing : String(v)
    if val !== nothing
        w = wake_of(val, stamp(at))
        w === nothing && return string("bad snooze value '", val,
                                       "' - use a span like 3d/2w/6mo/1y, or a date; ",
                                       "r is \"until it moves\" and x is \"forever\"")
        val = w
    end
    prev = get_field(it.url, "snooze")
    prevlast = get_field(it.url, "last_snooze")
    prevtouch = touched_at(it.url)
    prevread = mark_at(it.url, "done")       # raw: an undo puts back what was said
    # The wake is remembered beside the snooze, and outlives it: `last_snooze`
    # is what the pane reads once the snooze has gone, to say there was one.
    # Clearing a snooze by hand leaves it, for the same reason.
    set_fields(it.url, val === nothing ? ["snooze" => val] : ["snooze" => val, "last_snooze" => val], at)
    # "Not now" and "unread" are the same answer twice, so putting an item to
    # sleep marks it read - here, and in `wl snooze`, and by the refresh for a
    # value typed into `local.toml` by hand. Doing it now is what makes the row
    # leave the unread lane in the session where the key was pressed.
    #
    # Only on the way in. Clearing a snooze is not a claim about whether you
    # have read the thing; it takes the wake away and leaves the done stamp.
    # And the agent's bell with the stamp, as the woken snooze goes.
    rang = val === nothing ? String[] : agent_seen!(it.url)
    prevstamps = [k => get_field(it.url, k) for k in ("snooze_done", "snooze_read", "snooze_head")]
    if val !== nothing
        stamped = something(moved_of(it), stamp(at))
        # What the stamp was, beside what it is now, for the thread's rules
        # once the snooze has gone; see `thread_rules`.
        set_done(it.url, stamped)
        set_blocks!([it.url => snooze_stamps(prevread, stamped; head = item_head(it))])
    end
    # `set_fields` removes a key when handed nothing, so this is the undo
    # whether or not there was a snooze here before. The clock goes back after
    # it, not before: restoring the value writes through `set_fields`, which
    # stamps on the way past.
    push_undo!(st, Undo(string("snooze ", it.ref), it.url, () -> begin
        set_fields(it.url, ["snooze" => prev, "last_snooze" => prevlast])
        set_touched(it.url, prevtouch)
        set_done(it.url, prevread)
        set_blocks!([it.url => prevstamps])
        agent_ring!(rang)
    end; keys = ["snooze", "last_snooze", "touched", "done", "snooze_done",
                 "snooze_read", "snooze_head"],
         redo = () -> (val === nothing || agent_seen!(it.url); nothing)))
    # The seen axis is over the stamp just written and the `snoozed` tag over
    # the wake, so the row has to be able to leave or arrive on the strength of
    # either.
    refilter!(st)
    val === nothing ? "snooze cleared" : string("snoozed until ", when_str(val))
end

"""`;`: what is set on the item - a picker of the fields, the way `'` picks a
view, then what each needs: a flip, a list, or a line. Not a cursor on the
pane (DESIGN's decisions). Numbered, as the views are and for the same reason:
the same rows in the same order, reached by memory.

The first row is this machine: `track`, which was `wl track` alone, so setting
it meant leaving the browser for a shell and coming back to a row that had not
heard. Two levels, so it flips rather than asks, and is one undo, as a note is.

The rest reach GitHub - the milestone, who it is assigned to, who is asked to
review it, its state, its title - and are the one place a lowercase key does: the field is the
row, and a capital per field is three more keys the footer has no room for.
The note says so, and `z` never offers to undo them, as it never undoes `L`.
An adopted branch has nothing on GitHub to set, so it gets the first row alone.

The state is not a field with a list under it but the moves themselves, each
a row, so closing is `;`, a digit and the answer, with no list in between.
Close or reopen holds the state's old place, there on everything but a merged
pull request; the draft flip, which only an open pull request has, comes after
the title, so it is the row that comes and goes and the title keeps its number
- the same rule as the `off` row under `s`.
"""
function field_action(st::BState, ctrl::Controller, it::Item, at::DateTime)
    other = it.track == "loose" ? "normal" : "loose"
    opts = Tuple{String,Any}[(string("track      ", it.track, " \u2192 ", other), :track)]
    remote = !islocal(it)
    if remote
        # The metadata fetch is the fresher word on who is assigned and who
        # was asked; the row carries what the lane said, which is good enough
        # for the label while the fetch is still in the air.
        m = st.metakey == it.url ? st.meta : nothing
        who = m === nothing ? it.assignees : m.assignees
        push!(opts, (string("milestone  ", isempty(it.milestone) ? "none" : it.milestone), :milestone))
        push!(opts, (string("assignee   ", isempty(who) ? "none" : join(who, ", ")), :assignee))
        if it.is_pr
            asked = m === nothing ? nothing : vcat(m.requested, "@" .* m.teams)
            push!(opts, (string("reviewer   ", asked === nothing ? "loading\u2026" :
                                isempty(asked) ? "none" : join(asked, ", ")), :reviewer))
        end
        # A merged pull request has no state left to set.
        it.state == "OPEN"   && push!(opts, ("state      open \u2192 closed", :close))
        it.state == "CLOSED" && push!(opts, ("state      closed \u2192 open", :reopen))
        push!(opts, (string("title      ", it.title), :title))
        it.state == "OPEN" && it.is_pr &&
            push!(opts, (it.draft ? "state      draft \u2192 ready for review" :
                                    "state      open \u2192 draft", it.draft ? :ready : :draft))
    end
    push_view!(ctrl, ChooseView(string("Set on ", it.ref),
        remote ? "1 writes this machine; the rest reach GitHub, and z does not undo them" :
                 it.title,
        opts, which -> begin
            which === :track     ? (st.status = set_track!(st, it, other, at)) :
            which === :milestone ? milestone_action(st, ctrl, it) :
            which === :assignee  ? assignee_action(st, ctrl, it) :
            which === :reviewer  ? reviewer_action(st, ctrl, it) :
            which === :title     ? title_action(st, ctrl, it) :
                                   state_action(st, ctrl, it, which)
        end; numbered = true, filter = false))
end

"""Write the tracking level, as `wl track` writes it, with its undo; the row is
rewritten in place so the pane says it before the next refresh does."""
function set_track!(st::BState, it::Item, val::AbstractString, at::DateTime)
    prev = get_field(it.url, "track")
    prevtouch = touched_at(it.url)
    set_fields(it.url, ["track" => val], at)
    replace_item!(st, with(it; track = String(val)))
    push_undo!(st, Undo(string("track ", it.ref), it.url, () -> begin
        set_fields(it.url, ["track" => prev])
        set_touched(it.url, prevtouch)
        replace_item!(st, it)
    end; keys = ["track", "touched"],
         redo = () -> (replace_item!(st, with(it; track = String(val))); nothing)))
    string("tracking ", val)
end

"""One move of the state, picked straight from the `;` rows: `:ready` or
`:draft` for the draft flip, `:close` or `:reopen`. Closing and reopening ask
first, the way `M` asks: `;` then a digit then `↵` is the reflex the question
exists to interrupt, and the item is somebody else's as often as not. The
draft flip does not ask - it is reversible from the same row, and tells
nobody but the reviewers.
"""
function state_action(st::BState, ctrl::Controller, it::Item, which::Symbol)
    if which === :ready || which === :draft
        r = Events.set_draft(it.url, which === :draft)
        isempty(r) || (st.status = r; return)
        touch!(it.url)
        replace_item!(st, with(it; draft = which === :draft))
        st.status = which === :draft ? "now a draft" : "marked ready for review"
    else
        open = which === :reopen
        push_view!(ctrl, ConfirmView(string(open ? "Reopen " : "Close ", it.ref, "?"),
            [it.title, open ? "" : it.is_pr ? "Closed unmerged; M is the merge." : ""],
            () -> begin
                r = Events.set_open(it.url, open)
                isempty(r) || (st.status = r; return)
                touch!(it.url)
                replace_item!(st, with(it; state = open ? "OPEN" : "CLOSED"))
                st.status = string(open ? "reopened " : "closed ", it.ref)
            end))
    end
end

"""The title, in a line with the current one in it."""
function title_action(st::BState, ctrl::Controller, it::Item)
    push_view!(ctrl, PromptView(string("Title of ", it.ref), "\u21b5 writes it; empty is a cancel",
        b -> begin
            t = String(strip(b))
            (isempty(t) || t == it.title) && return
            r = Events.set_title(it.url, t)
            isempty(r) || (st.status = r; return)
            touch!(it.url)
            replace_item!(st, with(it; title = t))
            st.status = string("retitled ", it.ref)
        end; initial = it.title))
end

"""The milestone: one of the repository's open ones, or none. The one it is on
now is marked when it is among them; a closed milestone is on the row above
and nowhere in this list, and picking `none` is how to leave it."""
function milestone_action(st::BState, ctrl::Controller, it::Item)
    ms = try
        Events.milestones(it.repo)
    catch e
        st.status = string("could not list the milestones: ", first(sprint(showerror, e), 120))
        return
    end
    # `[@]`: one of them or none, a radio and not a box, so it is not marked
    # the way the toggles beside it - assignee, reviewer, label - are.
    mark(on) = on ? "[@] " : "[ ] "
    # No colour on a row: the picker styles the whole row for the cursor.
    opts = Tuple{String,Any}[(string(mark(m.title == it.milestone), m.title,
                                     isempty(m.due) ? "" : string("  ", m.due)),
                              m.number) for m in ms]
    push!(opts, (string(mark(isempty(it.milestone)), "none"), nothing))
    # The cursor starts on the one marked, so `↵` alone leaves it where it is.
    on = isempty(it.milestone) ? length(opts) :
         something(findfirst(m -> m.title == it.milestone, ms), 1)
    push_view!(ctrl, ChooseView(string("Milestone \u00b7 ", it.ref), "\u21b5 puts it on one; none takes it off", opts,
        n -> begin
            picked = n === nothing ? nothing : ms[findfirst(m -> m.number == n, ms)]
            title = picked === nothing ? "" : picked.title
            title == it.milestone && (st.status = string("already ", isempty(title) ? "on no milestone" : title); return)
            r = Events.set_milestone(it.url, n)
            isempty(r) || (st.status = r; return)
            touch!(it.url)
            replace_item!(st, with(it; milestone = title,
                                   milestone_due = picked === nothing ? "" : picked.due))
            st.status = picked === nothing ? "milestone cleared" : string("milestone ", title)
        end; selected = on))
end

"""Every login the list knows, for a picker of people: the ones `have` first,
then yourself, then the author axis, which is everyone who opened something
here. A row at the end for a login that is none of these, which asks."""
function people(st::BState, have::Vector{String}, extra::Vector{String} = String[])
    rest = filter(a -> !startswith(a, "@"), st.authors)
    all_ = unique(vcat(have, extra, login(), rest))
    filter!(!isempty, all_)
    sort(all_; by = l -> (!(l in have), l))
end

"""Who it is assigned to: toggle one, as a label is toggled - or several, space
marking each and `↵` sending them. The people the list knows are the
candidates, and the last row asks for one it does not."""
function assignee_action(st::BState, ctrl::Controller, it::Item)
    m = st.metakey == it.url ? st.meta : nothing
    have = m === nothing ? it.assignees : m.assignees
    logins = people(st, have, [it.author])
    opts = Tuple{String,Any}[(l, l) for l in logins]
    push!(opts, ("someone else\u2026", :other))
    marks = Union{Nothing,Bool}[[l in have for l in logins]; nothing]
    # What it is assigned to now, kept as each toggle lands, so the second of
    # a batch starts from the first and not from the list as it opened.
    cur = copy(have)
    go(who) = begin
        on = who in cur
        r = Events.toggle_assignee(it.url, who, !on)
        isempty(r) || return r
        touch!(it.url)
        cur = on ? filter(!=(who), cur) : sort(vcat(cur, who))
        now = cur
        replace_item!(st, with(it; assignees = now))
        # Still this item's: the cursor may have moved while the list was up.
        sm = st.meta
        st.metakey == it.url && sm !== nothing && (st.meta = merge(sm, (assignees = now,)))
        string(on ? "unassigned " : "assigned ", who)
    end
    push_view!(ctrl, ChooseView(string("Assignee \u00b7 ", it.ref), "\u21b5 toggles one; space marks several", opts,
        l -> l === :other ?
            push_view!(ctrl, PromptView(string("Assign ", it.ref, " to"), "a login",
                                        b -> (st.status = go(String(strip(b)))))) :
            (st.status = go(String(l)));
        marks, onmarks = ls -> (st.status = join([go(String(l)) for l in ls], "; "))))
end

"""Who is asked to review it: toggle one request, or a team's as `@slug` - or
several, space marking each. The people who have already reviewed are
candidates too - asking again is how a re-review is requested - and the author
never is, since GitHub refuses that. Needs the metadata fetch, which is where
the requests are read from."""
function reviewer_action(st::BState, ctrl::Controller, it::Item)
    it.is_pr || (st.status = "not a pull request"; return)
    m = st.metakey == it.url ? st.meta : nothing
    m === nothing && (st.status = "the reviewers have not loaded yet"; return)
    have = vcat(m.requested, "@" .* m.teams)
    cands = filter(!=(it.author), people(st, have, [r.login for r in m.reviews]))
    opts = Tuple{String,Any}[(l, l) for l in cands]
    push!(opts, ("someone else\u2026", :other))
    marks = Union{Nothing,Bool}[[l in have for l in cands]; nothing]
    cur = copy(have)
    go(who) = begin
        on = who in cur
        team = startswith(who, "@")
        r = Events.toggle_reviewer(it.url, lstrip(who, '@'), !on; team = team)
        isempty(r) || return r
        touch!(it.url)
        cur = on ? filter(!=(who), cur) : vcat(cur, who)
        now = cur
        sm = st.meta
        st.metakey == it.url && sm !== nothing &&
            (st.meta = merge(sm, (requested = filter(x -> !startswith(x, "@"), now),
                                       teams = String[lstrip(x, '@') for x in now if startswith(x, "@")])))
        string(on ? "withdrew the request to " : "asked ", who, on ? "" : " to review")
    end
    push_view!(ctrl, ChooseView(string("Reviewer \u00b7 ", it.ref),
        "\u21b5 toggles one; space marks several; @slug is a team", opts,
        l -> l === :other ?
            push_view!(ctrl, PromptView(string("Ask to review ", it.ref), "a login, or @slug for a team",
                                        b -> (st.status = go(String(strip(b)))))) :
            (st.status = go(String(l)));
        marks, onmarks = ls -> (st.status = join([go(String(l)) for l in ls], "; "))))
end

"""Toggle one label, chosen from this item's own and then its repository's.

Not `st.labels`, which is the filter's axis: every label on every row of every
repository, most of which this one does not have. And it was wrong in the
other direction too, since a label no row carries was not there to pick."""
function label_action(st::BState, ctrl::Controller, it::Item)
    islocal(it) && (st.status = string("nothing to L on - this is ", not_pr(it)); return)
    have = Set(it.labels)
    names = try
        Events.repo_labels(it.repo)
    catch e
        st.status = string("could not list the labels: ", first(sprint(showerror, e), 120))
        return
    end
    all_ = sort(unique(vcat(it.labels, names)); by = l -> (!(l in have), l))
    opts = [(l, l) for l in all_]
    # The row as each toggle leaves it, so the second of a batch starts from
    # the first and not from the list as it opened.
    cur = it
    go(l) = begin
        on = l in cur.labels
        r = Events.toggle_label(it.url, l, !on)
        isempty(r) || return r
        touch!(it.url)
        # The item is rewritten in place. It came from facts.json, which this
        # cannot write - so without this the metadata pane went on showing the
        # old set until the next refresh, and the status line had to apologise
        # for it.
        cur = withlabels(cur, on ? filter(!=(l), cur.labels) : sort(vcat(cur.labels, l)))
        replace_item!(st, cur)
        string(on ? "removed " : "added ", l)
    end
    push_view!(ctrl, ChooseView(string("Labels · ", it.ref), "↵ toggles one; space marks several", opts,
        l -> (st.status = go(l));
        marks = Union{Nothing,Bool}[l in have for l in all_],
        onmarks = ls -> (st.status = join([go(l) for l in ls], "; "))))
end

# --- context expansion ------------------------------------------------------

"""Head commit of a pull request: what the lanes carry, else one request.

`facts.json` has carried the sha since the lanes started selecting
`headRefOid`, which is every row of the dashboard and every import. The request
below is for the rest: a row the activity poll wrote, and a snapshot written
before the field was asked for.

A branch adopted into being an item answers from its checkout, every time:
its tip is a commit away from the survey's copy whenever there is work being
done on it, and one `rev-parse` is cheaper than being wrong about that.
"""
function head_sha(it::Item)::String
    islocal(it) && return local_head(it)
    isempty(it.head) || return it.head
    key = string("headsha:", it.repo, "#", it.number)
    hit = cache_get(key, 86_400.0)
    v = hit === nothing ? nothing : hit[1]
    v isa String && return v
    out = try
        jstr(jobj(rest("GET", "/repos/$(it.repo)/pulls/$(it.number)")[1], :head), :sha, "")
    catch
        ""
    end
    cache_put(key, out)
    String(out)
end

"""An adopted branch's tip as its checkout has it now, else as the survey saw
it, else empty - a branch since deleted, or a repo no longer pinned."""
function local_head(it::Item)::String
    repo = repo_path(it.repo)
    repo === nothing && return it.head
    try
        String(strip(git(repo, "rev-parse", "--verify", "--quiet",
                         string("refs/heads/", it.branch, "^{commit}"))))
    catch
        it.head
    end
end

"""The head a key records or measures from without waiting: the item's own,
and an adopted branch's checkout, which is one local `rev-parse` - never
`head_sha`'s request."""
item_head(it::Item) = islocal(it) ? local_head(it) : it.head

"""
    hunk_fence(nodes, i) -> (above, below)

The new-side lines the hunks either side of `i` already show: the last one of
the nearest hunk above in the same file, and the first one of the nearest hunk
below, each as far as `[`/`]` has widened it. `0` and `typemax(Int)` where there
is no such hunk, so the fence reads as a bound whether or not it is real.

Only hunks count as neighbours - the comment threads placed under a hunk and
the resolved-thread fold are stepped over - and only within the file, since the
next file's numbering says nothing about this one.
"""
function hunk_fence(nodes::Vector{Node}, i::Int)
    file = jstr(nodes[i].meta, :file, "")
    above, below = 0, typemax(Int)
    for j in (i - 1):-1:1
        m = nodes[j].meta
        (nodes[j].kind === :diff && haskey(m, "file")) || continue
        jstr(m, :file, "") == file &&
            (above = jint(m, :start, 0) + jint(m, :count, 0) - 1 + jint(m, :down, 0))
        break
    end
    for j in (i + 1):length(nodes)
        m = nodes[j].meta
        (nodes[j].kind === :diff && haskey(m, "file")) || continue
        jstr(m, :file, "") == file && (below = jint(m, :start, 0) - jint(m, :up, 0))
        break
    end
    (above, below)
end

"""
    expand_hunk!(nodes, i, it, dir, n) -> status

Widen hunk `i` by `n` lines above (`dir < 0`) or below (`dir > 0`), reading the
file from the pinned local checkout rather than the API - the objects are
already there, so expanding repeatedly costs nothing after the first fetch.

It stops where the file ends and where the next hunk of the same file begins,
counting what that one has been widened by: once the two show adjacent lines
there is nothing between them left to show, and a line shown twice would put
two rows under one number. The hunks stay two nodes with their own `↑`/`↓`
marks - n/N still step between them, and the marks still say how far each was
opened.
"""
function expand_hunk!(nodes::Vector{Node}, i::Int, it::Item, dir::Int, n::Int = 10)
    node = nodes[i]
    node.kind === :diff && haskey(node.meta, "file") ||
        return "not a hunk"
    repo = repo_path(it.repo)
    repo === nothing && return :needs_repo
    sha = head_sha(it)
    isempty(sha) && return "could not determine the head commit"
    # The remote that is this item's repository, which on a checkout of somebody
    # else's project is as often `upstream` as `origin` - and only that one
    # carries `refs/pull/N/head`.
    ensure_commit!(repo, sha, it.number; remote = remote_for(repo, it.repo)) ||
        return "commit $(first(sha, 8)) is not in $repo and could not be fetched"
    file = jstr(node.meta, :file, "")
    lines = file_at(repo, sha, file)
    lines === nothing && return "$file is absent at $(first(sha, 8))"

    # Typed as they are read: the meta is a `Dict{String,Any}`, and every sum
    # below would otherwise be a dynamic call.
    start, count = jint(node.meta, :start, 0), jint(node.meta, :count, 0)
    want_up = jint(node.meta, :up, 0) + (dir < 0 ? n : 0)
    want_down = jint(node.meta, :down, 0) + (dir > 0 ? n : 0)
    above, below = hunk_fence(nodes, i)
    lo = max(1, above + 1, start - want_up)
    hi = min(length(lines), below - 1, start + count - 1 + want_down)
    up, down = start - lo, hi - (start + count - 1)     # what the fence left
    node.meta["up"] = up
    node.meta["down"] = down

    # Through `inert` like the hunk itself was: the file is the same bytes the
    # diff came from, read off a checkout instead of gh.
    pre = [string(" ", first(inert(lines[i]))) for i in lo:(start - 1)]
    post = [string(" ", first(inert(lines[i]))) for i in (start + count):hi]
    node.raw = join(vcat(pre, split(jstr(node.meta, :body, ""), "\n"), post), "\n")
    node.cw = -1                                    # force a re-render
    # The context git named stays: it is the function the *change* is in, and
    # the lines widened in above it are unchanged ones.
    node.header = hunk_header(node)
    ""
end
