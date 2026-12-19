# Local checkouts: mapping GitHub repos to folders on disk, and reading file
# content out of them.
#
# Expanding the context around a hunk needs the whole file at the pull
# request's head commit. Asking GitHub for it is a request per expansion; a
# local clone already has the objects, or can fetch them once and keep them.
# So each repo is pinned to a checkout, and the mapping is asked for the first
# time it is needed rather than configured up front.
#
# The path the user gives may well be a worktree - resolving to the common git
# dir means one entry covers every worktree of the same repository.

# Kept as `repo:` blocks of `local.toml`, in the same flat namespace as the
# items: it is local, it is small, and it cannot be re-fetched - which is the
# only test this half of `data/` applies. `repos.toml` was a third file because
# it was written first, not because it is a different kind of thing.
const REPO_PREFIX = "repo:"

struct GitError <: Exception
    msg::String
    cmd::String     # what was run, when it was `git` that ran it; else ""
end
GitError(msg::AbstractString) = GitError(msg, "")
Base.showerror(io::IO, e::GitError) = print(io, e.msg)

"""What git said when it refused, for a pane: the command, then its `fatal:` and
`error:` lines.

A refusal of the arguments is one line and then the command's whole usage,
some eight thousand characters of it, and the first two hundred of that were
the line and a cut-off list of options. The line alone does not say what was
asked - "need two commit ranges" is about ranges nobody on the screen wrote -
so the command goes above it, its full shas cut to the eight the panes show.
Anything that is not a `GitError`, or one with no such line, is its message,
cut where the pane would cut it.
"""
function git_said(e)
    msg = sprint(showerror, e)
    e isa GitError || return first(msg, 300)
    said = [l for l in split(msg, '\n') if startswith(l, "fatal:") || startswith(l, "error:")]
    body = isempty(said) ? first(msg, 300) : join(said, "\n")
    isempty(e.cmd) && return body
    cmd = replace(e.cmd, r"\b([0-9a-f]{8})[0-9a-f]{32}\b" => s"\1")
    string("\$ ", first(cmd, 200), "\n", body)
end

"""Run git in `dir`, returning stdout. Throws GitError with stderr on failure.

Under `LC_ALL=C`, because everything git says here is read by this program
rather than by a person: `%(upstream:track)` in particular comes back as
`[ahead 3, behind 1]` through gettext, and would be parsed wrong - silently,
as no divergence at all - in any locale that translates it.
"""
function git(dir::AbstractString, args...; env = ())
    out, err = IOBuffer(), IOBuffer()
    cmd = addenv(Cmd(`git $(collect(String, args))`; dir = String(dir)), "LC_ALL" => "C", env...)
    try
        run(pipeline(cmd; stdout = out, stderr = err))
    catch
        throw(GitError(strip(String(take!(err))), join(["git"; collect(String, args)], ' ')))
    end
    String(take!(out))
end

"""A path as the user wrote it, with `~` meaning what they meant by it.

`register_repo!` expands on the way in, so anything this program wrote is
already absolute - but `repos.toml` says at the top of itself to edit it freely,
and a hand-written `~/src/julia` is exactly what somebody would put there. Read
raw it is not a directory, so the repo silently reads as unregistered and the
browser asks for the path again.

Not `abspath` as well: that would resolve a *relative* entry against whatever
directory `wl` happens to have been started in, which is a wrong answer that
looks like a right one. `~` is the one that has a meaning independent of where
you are standing.
"""
userpath(p::AbstractString) = isempty(p) ? String(p) : expanduser(String(p))

"The other way: a path under the home directory as `~/...`, for showing."
contractuser(p::AbstractString) =
    (h = rstrip(homedir(), '/'); startswith(p, h * "/") ? "~" * p[length(h)+1:end] : String(p))

"Every pinned repo: `owner/name -> {gitdir, worktree, remotes}`."
function load_repos()
    isfile(localfile()) || return Dict{String,Any}()
    raw = try
        parse_local()
    catch
        return Dict{String,Any}()
    end
    Dict{String,Any}(k[length(REPO_PREFIX)+1:end] => v
                     for (k, v) in raw if startswith(k, REPO_PREFIX) && v isa AbstractDict)
end

"""Write one repo's entry, or with `nothing` forget it.

A block at a time through the line editor, so an entry edited by hand keeps its
comment and its spelling: this file says at the top of itself that it can be
edited freely, and a whole-file rewrite is what that rules out.
"""
function save_repo!(name::AbstractString, fields)
    set_blocks!([string(REPO_PREFIX, name) =>
                 (fields === nothing ?
                  ["gitdir" => nothing, "worktree" => nothing, "remotes" => nothing] :
                  [String(k) => v for (k, v) in sort(collect(fields); by = first)])])
    nothing
end

"""The directory holding the real object store.

For a worktree this is the main repository's .git, so one mapping serves every
worktree of it and objects fetched through any of them are visible to all.
"""
common_gitdir(path) = strip(git(path, "rev-parse", "--path-format=absolute",
                                "--git-common-dir"))

"`owner/name` for every remote, so a checkout can be matched to a repo."
function remote_names(path)
    out = String[]
    for l in split(git(path, "remote", "-v"), "\n")
        m = match(r"github\.com[:/]+([^/\s]+)/([^/\s]+?)(?:\.git)?\s", l * " ")
        m === nothing || push!(out, string(m[1], "/", m[2]))
    end
    unique(out)
end

"Every remote that points at GitHub, by name: `\"origin\" => \"owner/name\"`."
function remote_repos(path)
    out = Dict{String,String}()
    for l in split(git(path, "remote", "-v"), "\n")
        m = match(r"^(\S+)\s+\S*github\.com[:/]+([^/\s]+)/([^/\s]+?)(?:\.git)?\s", l * " ")
        m === nothing || (out[String(something(m[1]))] = string(m[2], "/", m[3]))
    end
    out
end

"""What every local branch of one repository was set up to follow, read once.

`branch.<b>.remote` and `branch.<b>.merge` are git's own record of where a
branch came from, and they outlast the name: `gh pr checkout` names a fork's
`master` `<owner>/master` to keep off the project's, and this program names a
branch whose name is taken `pr<N>/<branch>` (`checkout_session!`,
`make_checkout!`), so the name a pull request's branch has here is not always
the name the pull request has for it. What gh writes is the fork's url (or
its remote's name, when the fork is a remote here) and `refs/heads/<head>` -
or, when the fork cannot be pushed to, the project's remote and
`refs/pull/N/head`. Either says whose the branch is, and the second says
which pull request outright. That record is the join `on_branch` and
`branch_carrier` read when the name does not answer.

One `git config --get-regexp` and one `git remote -v` for the whole
repository, rather than two calls per branch: the branch list has hundreds
of rows, and per-row shelling is what this file exists to avoid. Shared by
every worktree of the repository, since the config is the common directory's.
`branches` maps a name to `(remote, merge)` as written; `remotes` a remote's
name to `owner/repo`. A repository that cannot be read is an empty record,
which says nothing about anything, as before there was one.
"""
struct Tracking
    branches::Dict{String,Tuple{String,String}}
    remotes::Dict{String,String}
end

function Tracking(path::AbstractString)
    bs = Dict{String,Tuple{String,String}}()
    out = try
        git(path, "config", "--get-regexp", "^branch\\..*\\.(remote|merge)\$")
    catch
        ""                              # exit 1 is "nothing matched"
    end
    for l in split(out, '\n'; keepempty = false)
        m = match(r"^branch\.(.+)\.(remote|merge) (.*)$", l)
        m === nothing && continue
        b, v = String(something(m[1])), String(something(m[3]))
        r, mg = get(bs, b, ("", ""))
        bs[b] = m[2] == "remote" ? (v, mg) : (r, v)
    end
    rs = try remote_repos(path) catch; Dict{String,String}() end
    Tracking(bs, rs)
end

"An empty record: nothing known about any branch."
Tracking() = Tracking(Dict{String,Tuple{String,String}}(), Dict{String,String}())

"""`owner/repo` for what `branch.<b>.remote` holds: a remote's name, looked up
in the record, or a url - what `gh pr checkout` writes for a fork that is no
remote here - read for the repository it names. `""` when it is neither."""
function tracked_repo(t::Tracking, r::AbstractString)
    isempty(r) && return ""
    haskey(t.remotes, r) && return t.remotes[r]
    m = match(r"github\.com[:/]+([^/\s]+)/([^/\s]+?)(?:\.git)?/?$", r)
    m === nothing ? "" : string(m[1], "/", m[2])
end

"""What the local `branch` follows, as `(repo, ref)`: the repository its
remote is - `""` when git does not say, or the remote is not on GitHub - and
the ref there, `refs/heads/<name>` or `refs/pull/N/head`, or `""`."""
function follows(t::Tracking, branch::AbstractString)
    r, m = get(t.branches, String(branch), ("", ""))
    (tracked_repo(t, r), m)
end

"""The repository the local `branch` tracks, as `owner/repo`, or `""` when git
does not say. `branch.<b>.remote` is a remote's name, looked up in
[`remote_repos`](@ref), or the url itself, which is what `gh pr checkout`
writes for a fork's branch when the fork is no remote here. The one-branch
form of [`Tracking`](@ref), for a caller with one question."""
branch_tracks(path, branch::AbstractString) = first(follows(Tracking(path), branch))

"Path pinned to `name`, or nothing. Entries pointing at vanished folders are ignored."
function repo_path(name::AbstractString)
    d = get(load_repos(), String(name), nothing)
    d === nothing && return nothing
    p = userpath(jstr(d, :worktree, ""))
    isdir(p) ? p : nothing
end

"""Every pinned repo, with whether its checkout is still there.

`(name, path, there)`, sorted, and the path as it was written rather than as it
resolves - a `~` in a hand-edited entry is the user's text and worth showing
back to them unchanged.
"""
function pinned_repos()
    [(name = k, path = jstr(v, :worktree, ""),
      there = isdir(userpath(jstr(v, :worktree, ""))))
     for (k, v) in sort(collect(load_repos()); by = first)]
end

"""Forget the pinned repos whose checkouts are gone, and say which.

Never automatic, and that is the whole design: an entry can be missing because
the directory was deleted, or because an external disk is unplugged and will be
back this afternoon. `repo_path` already ignores what is not there, so nothing
is broken by leaving a stale entry - which means removing one can wait for
somebody to ask.
"""
function prune_repos!()
    gone = [name for (name, _, there) in pinned_repos() if !there]
    for name in gone
        save_repo!(name, nothing)
    end
    gone
end

"""Pin `name` to `path`, resolving worktrees and checking the remote matches.

The mismatch check is a warning rather than a refusal: forks, mirrors and
oddly-named remotes are all legitimate, and the user just said this is the one.
"""
function register_repo!(name::AbstractString, path::AbstractString)
    p = abspath(expanduser(String(path)))
    isdir(p) || throw(GitError("no such directory: $p"))
    gd = try
        common_gitdir(p)
    catch
        throw(GitError("not a git checkout: $p"))
    end
    rs = try remote_names(p) catch; String[] end
    save_repo!(name, Dict("worktree" => p, "gitdir" => gd,
                          "remotes" => join(rs, ",")))
    (path = p, gitdir = gd, matched = any(r -> lowercase(r) == lowercase(name), rs))
end

"""Worktrees of this repo, skipping ones whose folder is gone.

Each is `(path, branch, head, main)`. `branch` is empty on a detached head - a
real state for a worktree, and one the survey has to show rather than skip -
unless the head is only detached for the length of a rebase or bisect, in which
case it is the branch that is coming back (`returning_branch`). `main` marks
the primary checkout, which git always lists first.

A bare repository is listed first too, as `bare`, and is no worktree at all:
nothing is checked out in it and nothing can be, so it is not a place to
offer a shell (it was, as `(detached)  main`, 2026-09-22). It is left out,
and then no row is `main` - the linked worktrees of a bare repository are
siblings, none of them the one the others were made from - which makes
`main_worktree` the first of them and `worktree_dest` a path beside it
rather than beside `name.git`.
"""
function worktrees(path::AbstractString)
    out = NamedTuple{(:path, :branch, :head, :main),Tuple{String,String,String,Bool}}[]
    lines = split(git(path, "worktree", "list", "--porcelain"), "\n")
    # Record by record, each from its `worktree` line to the next, and read by
    # `worktree_entry` rather than by a `flush!` closure over the fields, which
    # would box every one of them. The first record is the main worktree.
    starts = findall(l -> startswith(l, "worktree "), lines)
    for (k, s) in enumerate(starts)
        e = k == length(starts) ? length(lines) : starts[k + 1] - 1
        w = worktree_entry(view(lines, s:e))
        w === nothing ||
            push!(out, (path = w.path, branch = w.branch, head = w.head, main = k == 1))
    end
    out
end

"""One record of `git worktree list --porcelain`, or `nothing` for a prunable or
bare one, which is no checkout to show.

A locked one whose folder is gone is never called prunable, that being what
the lock is for, so it is looked for here: every worktree made here is locked
([`WT_LOCK`](@ref)), and one deleted by hand would otherwise be a place to
open a shell in for good."""
function worktree_entry(ls::AbstractVector{<:AbstractString})
    cur, br, hd = String(ls[1][10:end]), "", ""
    for l in ls
        if startswith(l, "branch ")
            br = replace(String(l[8:end]), "refs/heads/" => "")
        elseif startswith(l, "HEAD ")
            hd = String(l[6:end])
        elseif startswith(l, "prunable") || l == "bare"
            return nothing
        elseif (l == "locked" || startswith(l, "locked ")) && !ispath(joinpath(cur, ".git"))
            return nothing
        end
    end
    (path = cur, branch = isempty(br) ? returning_branch(cur) : br, head = hd)
end

"""The branch a detached worktree is on its way back to, or `""`.

A rebase detaches HEAD and reattaches it when it is done, and a bisect does the
same, so for as long as either lasts `worktree list` shows a bare commit where
the branch was - and the pull request that branch carries drops off the row at
exactly the moment the work on it is hottest. git has not forgotten: the name is
in `rebase-merge/head-name` (`rebase-apply/` for `git am` and the old rebase)
and in `BISECT_START`, under the *worktree's* git directory, which for a linked
worktree is named by its `.git` file - read here rather than asked for, to keep
the survey at one `git` per repo. (`%(worktreepath)` does not help: git answers
it only for an attached head, so `branches` takes the answer from here.)

A `head-name` that is not a branch is the sha of an already-detached head being
rebased, which is no branch at all.
"""
function returning_branch(path::AbstractString)
    dot = joinpath(path, ".git")
    gd = if isdir(dot)
        dot
    elseif isfile(dot)
        m = match(r"^gitdir:\s*(.+?)\s*$"m, read(dot, String))
        m === nothing && return ""
        p = String(something(m[1]))
        isabspath(p) ? p : normpath(joinpath(path, p))
    else
        return ""
    end
    for f in ("rebase-merge/head-name", "rebase-apply/head-name", "BISECT_START")
        p = joinpath(gd, f)
        isfile(p) || continue
        n = replace(strip(readline(p)), r"^refs/heads/" => "")
        (isempty(n) || occursin(r"^[0-9a-f]{40}$", n)) && return ""
        return n
    end
    ""
end

"""The primary checkout of the repository `path` belongs to.

git lists the main worktree first and always, which is the only thing that
tells it apart from the linked ones. It matters because a new worktree wants to
be made beside the original rather than beside whichever copy the request came
from - a directory of siblings, not a chain of them.
"""
main_worktree(path::AbstractString) =
    (ws = worktrees(path); isempty(ws) ? String(path) : first(ws).path)

"""Where a worktree for `branch` would go, unless the user says otherwise.

Beside the main checkout and named after it, so `jn/fix` in `~/src/julia`
suggests `~/src/julia-jn-fix`. Slashes become dashes: a branch name is a path
of its own, and honouring that would put the checkout inside directories nobody
asked for and leave `julia-jn` behind when the branch is gone.
"""
function worktree_dest(path::AbstractString, branch::AbstractString)
    m = String(rstrip(main_worktree(path), '/'))
    joinpath(dirname(m), string(basename(m), "-", replace(branch, "/" => "-")))
end

"""How every worktree made here is added: locked from the moment it exists, so
neither `git worktree remove` - with `--force` - nor `prune` takes it. An agent
tidying up after itself runs both, and the worktree it takes may be another
agent's, or yours. The reason is what git says in refusing, so it is written
to whoever is trying."""
const WT_LOCK = ("worktree", "add", "--quiet", "--lock",
                 "--reason", "made by wl; ask its owner before removing it")

"""Check `branch` out in a new worktree at `at`, and say where it landed.

Only for a branch that is checked out nowhere: git refuses a second worktree on
the same branch, and that refusal is what lets the branch list claim a branch
either has a place or has none.

With `from`, the branch is not here yet and is made there, tracking `from` -
a remote-tracking ref, named in full. With `base` instead, it is made there
and tracks nothing: a branch of your own, started from the default branch or
wherever you said, has no upstream until it is pushed. Said outright rather than left to git's
guess from the bare name, which makes a local branch off the one remote that
has it and refuses with `invalid reference` the moment two remotes do: a
checkout with `origin` on the fork and `upstream` on the project carries the
project's release branches on both.

The path is resolved on the way out rather than on the way in - `realpath`
wants the directory to exist, and a worktree is matched to its row and to its
sessions by the resolved form, so the unresolved one would fail to find what it
had just made.
"""
function add_worktree!(path::AbstractString, branch::AbstractString, at::AbstractString;
                       from::AbstractString = "", base::AbstractString = "")
    dest = abspath(expanduser(String(at)))
    if !isempty(base)
        git(path, WT_LOCK..., "--no-track", "-b", String(branch), dest,
            String(base))
    elseif isempty(from)
        git(path, WT_LOCK..., dest, String(branch))
    else
        git(path, WT_LOCK..., "--track", "-b", String(branch), dest,
            String(from))
    end
    try realpath(dest) catch; dest end
end

have_commit(path, sha) =
    try; git(path, "cat-file", "-e", string(sha, "^{commit}")); true; catch; false; end

"""The `gh pr checkout` line a pane runs first, as shell text.

`gh` rather than `git`, because the branch of a pull request from a fork is
on no remote this checkout has: `refs/pull/N/head` is on the project's
remote, and gh fetches it into a branch of the head's name and points that
branch's upstream at the fork, which is what `git push` from it needs. For a
branch of the project's own it is the tracking checkout git would have made.
The url and not the number, so which repository is not left to gh to infer
from the remotes - a checkout of somebody else's project has two.

`as` is the local branch to make, when the head's own name will not do. Left
to itself gh uses the head's name, and when a branch of that name is already
here it fetches `refs/pull/N/head` *into it*: a fork's pull request from its
`master` would fast-forward this checkout's `master` onto the fork's commits
when it could, and be refused when `master` is checked out somewhere, which
it always is. Neither is a checkout of the pull request.

Text and not a run, because the fetch is the one slow thing between a key
and its pane, and it used to hold the whole browser for as long as the
network took (`checkout_pr!`, until 2026-10-26). It runs in the session
instead, ahead of the shell or the agent, where its progress and its
complaint - a changed file the branch would overwrite, no network - are
on the screen in gh's own words ([`enter_session`](@ref)). gh is named by
the path this process would have run it at, so the pane runs the same one
whatever the server's `PATH` says; one that is not here is left to the
shell to say so.

**A branch the remote has deleted is rebuilt from its sha.** gh fetches a
branch of the project's own - or of a fork that is a remote here - by its
name, `+refs/heads/<b>`, and once a close or a merge has deleted it that
fetch is `couldn't find remote ref` and the checkout is refused, for a pull
request whose head GitHub still serves by sha (`ensure_commit!`). So `gone`,
`(remote, branch, sha, from)` - the remote gh fetches the head from, the
head's name there, `headRefOid`, and the project's remote to fetch it by sha
from ([`pr_checkout_line`](@ref)) - adds a second try after gh's: asked only
when gh failed, and taken only when that remote answers that it has no such
branch (`ls-remote --exit-code` is 2 for exactly that), so a dirty tree or
no network is still gh's complaint above a shell. It makes `as` (or the
head's name) at the sha, with no upstream, there being none to follow - or
checks out the local branch of that name when there is one, which gh would
have used and then failed to update.
"""
function checkout_pr_line(url::AbstractString; as::AbstractString = "",
                          gone::Union{Nothing,NTuple{4,String}} = nothing)
    gh = something(Sys.which("gh"), "gh")
    line = string(shquote(gh), " pr checkout ", shquote(url),
                  isempty(as) ? "" : string(" --branch ", shquote(as)))
    gone === nothing && return line
    rem, branch, sha, from = gone
    (isempty(branch) || match(r"^[0-9a-f]{40}$", sha) === nothing) && return line
    name = isempty(as) ? branch : String(as)
    q = shquote
    string("{ ", line, " || { git ls-remote --exit-code ", q(rem), " ",
           q("refs/heads/" * branch), " >/dev/null 2>&1; [ \$? -eq 2 ] && ",
           "printf 'wl: %s is gone from %s, so this is its last head, %s\\n' ",
           q(branch), " ", q(rem), " ", q(first(sha, 8)), " >&2 && ",
           "if git rev-parse --quiet --verify ", q("refs/heads/" * name),
           " >/dev/null; then git checkout ", q(name), "; else ",
           "{ git cat-file -e ", q(sha * "^{commit}"), " 2>/dev/null || ",
           "git fetch --quiet --no-write-fetch-head --no-auto-gc ", q(from), " ", q(sha),
           "; } && git checkout --quiet --no-track -b ", q(name), " ", q(sha), "; fi; }; }")
end

"""Run the shell text `line` in `dir` to completion, for a session that is
already running and cannot be handed it ([`checkout_session!`](@ref)): the
same words the pane would run, so the two ways cannot drift. Throws
`GitError` with what was said on stderr, which is gh's or git's complaint."""
function run_line(dir::AbstractString, line::AbstractString)
    out, err = IOBuffer(), IOBuffer()
    cmd = addenv(Cmd(`sh -c $line`; dir = String(dir)), "LC_ALL" => "C")
    try
        run(pipeline(cmd; stdout = out, stderr = err))
    catch e
        e isa Base.IOError && throw(GitError("could not run sh: " * e.msg))
        msg = strip(String(take!(err)))
        throw(GitError(isempty(msg) ? "checkout failed" : msg))
    end
    nothing
end

"""A new worktree at `at`, detached on `HEAD`, for a pull request whose branch
this repository does not have - a fork's, before anything fetched it - or has
only the name of. `add_worktree!` wants a branch that is here, and what is
always here is `HEAD`; the pane then runs gh inside
([`checkout_pr_line`](@ref)), which makes the branch and moves onto it.

Only the worktree is made here, and it is git's and quick: every way *this*
fails is a path that wants correcting, and the prompt comes back with git's
word for it ([`make_checkout!`](@ref)). What gh may refuse is refused in the
pane, and the worktree stays - detached, with a shell in it and the
complaint above the prompt, which is where a retry is typed. It used to be
taken away again on gh's failure, when gh ran here.
"""
function add_worktree_detached!(path::AbstractString, at::AbstractString)
    dest = abspath(expanduser(String(at)))
    git(path, WT_LOCK..., "--detach", dest)
    try realpath(dest) catch; dest end
end

"""What `git status` says about `path`, short, for a question about switching
it or moving its branch: the head commit, how the branch stands to its
upstream, and the changed files - up to `limit` of them and a count of the
rest, or `none`. Each row is a [`noterow`](@ref): `head`, `upstream`,
`changes`, for the label column of the question it is in. Untracked files are left out for `changes`'s reason - a
build tree is full of them - and a status that cannot be read is one row
saying why.

The head is `<sha> <subject>`: which commit the copy is on is the question's
subject as much as which branch, and a branch name says nothing about it.
The standing is git's own `## <branch>...<upstream> [ahead n, behind m]`,
turned round to read - and when the branch is behind, whether a force push
from here would go: `--force-if-includes` refuses a push when the upstream's
tip was never in the branch's history, which is [`branch_included`](@ref)
asked the way the push asks it. Said only when there is something to say:
a branch level with its upstream, or ahead of it alone, pushes without a
force at all.
"""
function status_preview(path::AbstractString; limit::Int = 8)
    out = try
        git(path, "--no-optional-locks", "status", "--short", "--branch",
            "--untracked-files=no")
    catch e
        e isa GitError || rethrow()
        return [noterow("status", string("git status failed: ", oneline(e.msg)))]
    end
    ls = String[String(l) for l in split(out, '\n'; keepempty = false)]
    head = try
        strip(git(path, "log", "-1", "--format=%h %s"))
    catch
        ""
    end
    rows = isempty(head) ? String[] : [noterow("head", oneline(head))]
    if !isempty(ls) && startswith(ls[1], "## ")
        standing = branch_standing(path, popfirst!(ls)[4:end])
        isempty(standing) || push!(rows, noterow("upstream", standing))
    end
    # "none" and not "clean", which was a word with nothing in front of it
    # to say what was clean; and each file under the label, the way `git
    # status --short` lines them up.
    isempty(ls) && return push!(rows, noterow("changes", "none"))
    more = length(ls) > limit ? [string("\u2026 and ", length(ls) - limit, " more")] : String[]
    vcat(rows, [noterow(i == 1 ? "changes" : "", l) for (i, l) in enumerate(vcat(first(ls, limit), more))])
end

"""The branch row of `git status --branch`, `<b>...<u> [ahead n, behind m]`,
read into one line about where the branch stands - or `""` when it stands
nowhere in particular: no upstream, or level with it."""
function branch_standing(path, line::AbstractString)
    m = match(r"^(\S+?)\.\.\.(\S+)(?: \[(.*)\])?$", line)
    m === nothing && return ""
    branch, up, counts = something(m[1]), something(m[2]), something(m[3], "")
    ahead = (x = match(r"ahead (\d+)", counts)) === nothing ? 0 : parse(Int, something(x[1]))
    behind = (x = match(r"behind (\d+)", counts)) === nothing ? 0 : parse(Int, something(x[1]))
    (ahead == 0 && behind == 0) && return ""
    parts = String[]
    ahead > 0 && push!(parts, string(ahead, " ahead"))
    behind > 0 && push!(parts, string(behind, " behind"))
    s = string(join(parts, ", "), " ", up)
    behind == 0 && return s
    string(s, " \u00b7 ", branch_included(path, branch, up) ?
           string("a force push would pass: ", branch, " had ", up, "'s tip and moved off it") :
           string("a force push would be refused: ", up, " has commits ", branch, " never had"))
end


"""Which remote points at `repo`, or `origin` when none does.

A checkout of somebody else's project has two, and which one is called `origin`
is whichever way round the user cloned it: the Term.jl checkout beside this one
has `origin` on the fork and `upstream` on the project. That decides where the
fetch below can work at all - `refs/pull/N/head` exists only on the project, and
a fork does not carry one.
"""
function remote_for(path, repo::AbstractString)
    want = lowercase(String(repo))
    try
        for l in split(git(path, "remote", "-v"), "\n")
            m = match(r"^(\S+)\s+\S*github\.com[:/]+([^/\s]+)/([^/\s]+?)(?:\.git)?\s",
                      l * " ")
            m === nothing && continue
            lowercase(string(m[2], "/", m[3])) == want && return String(something(m[1]))
        end
    catch
    end
    "origin"
end

"""Make `sha` available locally, fetching the pull request head if need be.

Fetched once and kept: the point of pinning a checkout is that expanding
context afterwards costs nothing.

**A head that was force-pushed away is still fetchable, and that was measured
rather than assumed.** The worry was that `done_head` names a commit reachable
from no ref once the branch has been rewritten over it, so there would be
nothing to diff against. GitHub serves it anyway: three orphaned heads taken
from `HeadRefForcePushedEvent` on FedeClaudi/Term.jl - from 2026-09-02,
2026-06-03 and 2025-07-25 - all came back from `git fetch <remote> <sha>` on
2026-09-11, the oldest of them fourteen months after it stopped being anybody's
head. That is why the bare sha is a real second try and not a formality.

Objects only: no ref is given for either spec, and `--no-write-fetch-head`
keeps the fetch from writing `FETCH_HEAD`, which is one file for every
worktree of the repository and the last thing the user's own fetch or pull
left there - two of these at once from two worktrees would tear it, and one
of them would overwrite what a `git pull` was about to read. The commit is
held by nothing until something points at it, and is fetched again when a
`gc` has taken it, which is what the fetch was for the first time.

`--no-auto-gc` on this fetch and on `fetch_base!`'s, because a fetch that
brought enough loose objects then runs `git maintenance run --auto` over the
whole repository before it returns - a repack of a checkout the size of
julia's, held against a key press, and in an object store every worktree of
the repository shares, while agents in the others are working in it. Leaving
it to the user's own fetches and `git gc` costs nothing: these add a few
objects at a time.
"""
function ensure_commit!(path, sha, prnum::Integer; remote::AbstractString = "origin")
    have_commit(path, sha) && return true
    for spec in ("pull/$prnum/head", string(sha))
        try
            git(path, "fetch", "--quiet", "--no-write-fetch-head", "--no-auto-gc", remote, spec)
            have_commit(path, sha) && return true
        catch
        end
    end
    false
end

"What a branch name may look like before it is written into a refspec."
const REF_OK = r"^[A-Za-z0-9][A-Za-z0-9._/-]*$"

"""Bring the base up to date locally, and answer with what to measure from:
its sha, or the ref holding it.

The merge base is measured against this, so a stale copy is a wrong answer
rather than merely an old one: every commit the base has gained since this
checkout last heard of it falls *inside* the range and is reported as part of
what somebody pushed. One ref and one round trip - 0.26-0.52s against a current
checkout - which is the same order as the two head fetches beside it.

An explicit refspec, so what moves is the remote-tracking ref. `FETCH_HEAD`
would be fresher and is a single file shared by every worktree of the
repository, which two of these running at once would tear.

**The base's sha beats its ref.** `sha` is the item's `base_sha` -
`baseRefOid`, where GitHub saw the base in the same answer the head came
in - so the two heads and it agree by construction, and a sha the checkout
has costs no round trip at all. A ref is only as good as its last fetch,
and it can be a stale copy of a branch that is not there any more: a stacked
pull request's base is another pull request's branch, merging the stack
deletes it, and the tracking ref nothing prunes kept julia#63576's
`adienes/unsafe-memoryref-access` as a fetch a month before saw it, ahead
of a rebase over master - so `p` reported every commit master gained in
between as pushed (2026-11-09). A deleted branch keeps its `baseRefOid`.

So the sha when there is one: fetched with its branch when it is not here,
which is where it normally is, and by itself when the branch is gone. The
ref only without one - a record from before the lanes carried it, or a sha
neither fetch brought - and never the copy of a branch the remote says it
has not got (`:missing`); then `""`, and the merge base of the heads is the
guess.
"""
function ensure_base!(path, repo::AbstractString, base::AbstractString;
                      sha::AbstractString = "")
    # Checked as a sha, since it goes to git as an argument.
    sha = match(r"^[0-9a-f]{40}$", sha) === nothing ? "" : String(sha)
    !isempty(sha) && have_commit(path, sha) && return sha
    st = fetch_base!(path, repo, base)
    if !isempty(sha)
        # By sha alone, which GitHub serves for a commit no branch holds any
        # more (`ensure_commit!`).
        have_commit(path, sha) || try
            git(path, "fetch", "--quiet", "--no-write-fetch-head", "--no-auto-gc",
                remote_for(path, repo), sha)
        catch
        end
        have_commit(path, sha) && return sha
    end
    # No network, no such remote: whatever is already here is still worth
    # measuring against - it is only ever too old, never wrong about which
    # commits are the base's. No such branch is the other thing.
    st === :missing ? "" : base_ref(path, repo, base)
end

"""The round trip of [`ensure_base!`](@ref) alone: `:fetched` when the base
branch was brought up to date, `:missing` when the remote answered and has no
branch of that name, `:failed` for the rest - no network, no such remote, a
name no branch can have.

`:missing` is the one answer that says the *name* is wrong, and a wrong name
is the one way a merge base lands months back (`default_base`): git's
`couldn't find remote ref`, which it has said in those words throughout.
"""
function fetch_base!(path, repo::AbstractString, base::AbstractString)
    (isempty(base) || match(REF_OK, base) === nothing) && return :failed
    r = remote_for(path, repo)
    try
        git(path, "fetch", "--quiet", "--no-auto-gc", r, "+refs/heads/$base:refs/remotes/$r/$base")
        :fetched
    catch e
        e isa GitError && occursin("couldn't find remote ref", e.msg) ? :missing : :failed
    end
end

"Which of these commits are here, asked of git once for all of them."
function have_commits(path, shas::Vector{String})
    isempty(shas) && return String[]
    here = try
        Set(split(git(path, "rev-list", "--no-walk=unsorted", "--ignore-missing", shas...;
                      # Here, and not somewhere a partial clone could get it.
                      env = ("GIT_NO_LAZY_FETCH" => "1",)), '\n'))
    catch
        return String[]
    end
    filter(in(here), shas)
end

"""Bring commits here by sha, all in one round trip, and answer with the ones
that are here after it. One GitHub no longer serves fails the whole fetch and is
named in what it says, so it is left out and the rest asked for again."""
function ensure_shas!(path, repo::AbstractString, shas::Vector{String})
    # Checked as shas, since they go to git as arguments.
    shas = filter(s -> match(r"^[0-9a-f]{40}$", s) !== nothing, unique(shas))
    want = setdiff(shas, have_commits(path, shas))
    while !isempty(want)
        try
            git(path, "fetch", "--quiet", "--no-write-fetch-head", "--no-auto-gc",
                remote_for(path, repo), want...)
            break
        catch e
            n = length(want)
            e isa GitError && filter!(s -> !occursin(s, e.msg), want)
            length(want) == n && break
        end
    end
    have_commits(path, shas)
end

"""The ref holding the base branch as this checkout last heard of it, or `""`.

The remote-tracking ref first, then a local branch of the name. What
[`ensure_base!`](@ref) answers with once it has fetched, and the answer on its
own for a caller that must not wait on the network - a key press that opens
an editor - and can live with a base that is only ever too old.
"""
function base_ref(path, repo::AbstractString, base::AbstractString)
    (isempty(base) || match(REF_OK, base) === nothing) && return ""
    r = remote_for(path, repo)
    for cand in ("refs/remotes/$r/$base", "refs/heads/$base")
        try
            git(path, "rev-parse", "--verify", "--quiet", cand)
            return cand
        catch
        end
    end
    ""
end

"The newest commit two revisions share, or empty when they share none."
merge_base(path, a, b) =
    try; String(strip(git(path, "merge-base", string(a), string(b)))); catch; ""; end

"""The pull request's diff as the checkout computes it, or `nothing` when the
checkout cannot: `git diff` from the merge base of the base branch and `head`
to `head`, which is the diff GitHub serves for it.

The head is fetched when it is not here - `refs/pull/N/head`, as `p` and
`]` do. The base is measured from `base_sha`, where the lanes saw the base
branch, and with both shas in the checkout the merge base is a local
question and nothing goes over the network: git is the cache, and there is
nothing to key a diff by. A base sha the checkout lacks is fetched by its
branch, once.

Without a base sha - a record from before the lanes carried one, or a base
the fetch did not bring - the base *branch* answers, and it has to be
fetched every time: a copy of it older than the fork point is the one thing
that makes this diff wrong rather than late, the base's own commits coming
out as the pull request's, and nothing local tells that copy apart from a
branch made off the current tip, since both have the base as an ancestor of
the head. When that fetch fails and the base is an ancestor, the checkout
says nothing and gh's copy is the better answer.

`-M` because GitHub detects renames; the prefixes said outright because
`diff.noprefix` in someone's config would take the `b/` that `hunk_nodes`
strips; `--no-ext-diff` and `--no-color` because a difftool or `color.ui`
would put something that is not a diff on the pipe.
"""
function pr_diff(path, repo::AbstractString, prnum::Integer, base::AbstractString,
                 base_sha::AbstractString, head::AbstractString)
    isempty(head) && return nothing
    ensure_commit!(path, head, prnum; remote = remote_for(path, repo)) || return nothing
    from = ""
    if !isempty(base_sha)
        have_commit(path, base_sha) || fetch_base!(path, repo, base)
        have_commit(path, base_sha) && (from = base_sha)
    end
    if isempty(from)
        fetched = fetch_base!(path, repo, base) === :fetched
        from = base_ref(path, repo, base)
        isempty(from) && return nothing
        fetched || !is_ancestor(path, from, head) || return nothing
    end
    mb = merge_base(path, from, head)
    isempty(mb) && return nothing
    try
        commits_diff(path, mb, head; from_parent = false)
    catch
        nothing
    end
end

"""A local branch's diff, as `pr_diff` measures a pull request's: from the
merge base of `base` and `head` to `head`; `nothing` when the checkout has
no copy of the base or the two share no history; `:missing` when the remote
has no branch called `base`.

The base is fetched first, as `pr_diff` fetches it without a base sha, but a
fetch that fails is not the end of it: there is no gh copy to fall back to
for a branch nobody has pushed, so a copy of the base that is only ever too
old is the answer - wrong only for a branch rebased past it, and the base's
own commits are then what is drawn as the branch's.

A base the remote has *not got* is another matter: the name is wrong, not
old, and the local copy of it - a remote-tracking ref nothing prunes, or a
branch of the same name - is a branch of some other repository or of this
one's past. The merge base against it is wherever that forked off, and the
diff from there is everything since (132,528 commits of llvm, 2026-10-15,
against the `julia-main` that `origin/HEAD` still named after `origin` was
pointed at llvm's repository). Said rather than drawn.
"""
function branch_diff(path, repo::AbstractString, base::AbstractString,
                     head::AbstractString)
    (isempty(head) || !have_commit(path, head)) && return nothing
    fetch_base!(path, repo, base) === :missing && return :missing
    from = base_ref(path, repo, base)
    isempty(from) && return nothing
    mb = merge_base(path, from, head)
    isempty(mb) && return nothing
    try
        commits_diff(path, mb, head; from_parent = false)
    catch
        nothing
    end
end

"""The pull request's own commits, oldest first, as `(sha, subject)`: from the
merge base of the base and `head` to `head`, as `pr_diff` measures. Only what
the checkout already has - a key press does not wait on a fetch, and a `d`
that has drawn the diff from here has fetched both ends - so `nothing` when it
has not got them."""
function pr_commits(path, repo::AbstractString, base::AbstractString,
                    base_sha::AbstractString, head::AbstractString)
    (isempty(head) || !have_commit(path, head)) && return nothing
    from = !isempty(base_sha) && have_commit(path, base_sha) ? String(base_sha) :
           base_ref(path, repo, base)
    isempty(from) && return nothing
    mb = merge_base(path, from, head)
    isempty(mb) && return nothing
    out = try
        git(path, "log", "--reverse", "--format=%H%x09%s", string(mb, "..", head))
    catch
        return nothing
    end
    Tuple{String,String}[(String(first(f)), String(get(f, 2, "")))
                         for f in (split(l, '\t'; limit = 2)
                                   for l in split(out, '\n'; keepempty = false))]
end

"""One commit's message as the checkout has it - `(subject, body, by, at)`,
the author's name and the commit time as a `Z` stamp - or `nothing` when the
checkout has not got the commit. `%B` rather than `%s`/`%b`: git folds a
subject written over two lines into one for `%s`, and the message is wanted
as it was written."""
function commit_message(path, sha::AbstractString)
    out = try
        git(path, "log", "-1", "--format=%an%x00%ct%x00%B", String(sha), "--")
    catch
        return nothing
    end
    f = split(out, '\0'; limit = 3)
    length(f) == 3 || return nothing
    at = tryparse(Int, strip(f[2]))
    ls = split(rstrip(f[3]), '\n')
    body = join(ls[2:end], '\n')
    (String(strip(ls[1])), String(strip(body, '\n')), String(strip(f[1])),
     at === nothing ? "" : stamp(unix2datetime(at)))
end

"""The diff a run of commits makes: from the parent of `first` to `last` - or
from `first` itself, which is how `pr_diff` and `branch_diff` diff from a
merge base. The flags are `pr_diff`'s, for its reasons."""
commits_diff(path, first, last; from_parent::Bool = true) =
    git(path, "diff", "-M", "--no-color", "--no-ext-diff",
        "--src-prefix=a/", "--dst-prefix=b/",
        from_parent ? string(first, "^") : string(first), string(last))

"Is `a` reachable from `b`? False rather than an error when either is missing."
is_ancestor(path, a, b) =
    try; git(path, "merge-base", "--is-ancestor", string(a), string(b)); true
    catch; false; end

"""Did the local `branch` ever contain `tip`, at any position its reflog
remembers?

`git push --force-if-includes`'s question, asked for the other direction. A
branch that is behind its upstream is one of two things ancestry cannot tell
apart: one that upstream moved away from while nobody here was looking, and
one that was rewound *from* a position that had those commits - a reset, a
rebase in progress, a commit dropped on purpose. The reflog can: if any past
position of the branch contains the tip, the tip was here and was moved away
from deliberately, and an offer to fast-forward would undo that. If none did,
upstream moved unseen.

One `rev-list` over every remembered position rather than an ancestry test
per entry: the count of commits reachable from `tip` and from none of them is
zero exactly when some position contains it. Capped at the newest 200 - the
reflog of a long-lived branch runs to thousands, and a rewind that far back
is not the case this is for. A branch with no reflog (expired at ninety days
by default, or `core.logAllRefUpdates` off) never included anything, which
errs towards the offer.
"""
function branch_included(path, branch::AbstractString, tip::AbstractString)
    (isempty(branch) || isempty(tip)) && return false
    log = try
        git(path, "reflog", "show", "-n", "200", "--format=%H", "refs/heads/" * branch)
    catch
        return false
    end
    hs = split(log, '\n'; keepempty = false)
    isempty(hs) && return false
    n = try
        strip(git(path, "rev-list", "--count", string(tip), "--not", String.(hs)...))
    catch
        return false
    end
    n == "0"
end

"""How the local `branch` stands to `tip`, as `(ahead, behind)`: commits on
the branch not reachable from the tip, and the reverse. `nothing` when either
is missing."""
function branch_lag(path, branch::AbstractString, tip::AbstractString)
    out = try
        git(path, "rev-list", "--left-right", "--count",
            string("refs/heads/", branch, "...", tip))
    catch
        return nothing
    end
    m = match(r"^(\d+)\s+(\d+)", strip(out))
    m === nothing ? nothing :
        (ahead = parse(Int, something(m[1])), behind = parse(Int, something(m[2])))
end

"""Two lines when `push.useForceIfIncludes` is off in this checkout - what it
breaks, and the command that mends it - or none. A paragraph of their own in
the questions that carry them, set apart from the facts about the copy.

`--force-with-lease` on its own checks the remote against
`refs/remotes/<r>/<b>`, and any fetch moves that ref: gh's, when it checks a
pull request of the project's own out (`+refs/heads/<b>:refs/remotes/<r>/<b>`),
an editor's in the background, a `git fetch` of the user's own a minute
before. A lease refreshed that way passes for commits the user never saw.
`push.useForceIfIncludes` closes it - the push then also wants the lease's
tip in the branch's own history, which a fetch cannot put there.

This program's own fetches move the tracking ref too (`fetch_base!`, and
`pr_branch_here` through it), on purpose: a fresh one is what makes `git show
origin/<b>` and ahead/behind true. Keeping them off it would not close the
hole anyway - the user runs `gh pr checkout` by hand as often as through `y`.
So the line is about the setting and not about any one fetch, said where a
branch is already the question - the checkout and fast-forward offers - so it
is read next to the branch it protects. Read through git in the checkout, so
a global setting counts.
"""
function lease_note(path, repo::AbstractString, branch::AbstractString)
    v = try
        strip(git(path, "config", "--type=bool", "--get", "push.useForceIfIncludes"))
    catch
        ""
    end
    v == "true" && return String[]
    r = remote_for(path, repo)
    [string("fetches move ", r, "/", branch, ", which breaks --force-with-lease;"),
     "git config --global push.useForceIfIncludes true fixes it"]
end

"How many commits `b` has that `a` does not, and 0 when git will not say."
function commits_ahead(path, a, b)
    try
        parse(Int, strip(git(path, "rev-list", "--count", string(a, "..", b))))
    catch
        0
    end
end

"How many commits `head` has that none of `bases` does, and 0 when git will not say."
function commits_beyond(path, head, bases::Vector{String})
    try
        parse(Int, strip(git(path, "rev-list", "--count", string(head), "--not", bases...)))
    catch
        0
    end
end

"Every newest commit two revisions share: more than one in a criss-cross history."
merge_bases(path, a, b) =
    try
        String.(split(git(path, "merge-base", "--all", string(a), string(b)), '\n'; keepempty = false))
    catch
        String[]
    end

"""Run `f(env)` with an object store of its own over the checkout's: git reads
everything the checkout has through it, what it writes goes to a directory that
is thrown away after, and nothing lands in the checkout. For a commit made only
so that a command which takes nothing but commits can be asked."""
function scratch_objects(f, path)
    objs = strip(git(path, "rev-parse", "--path-format=absolute", "--git-path", "objects"))
    mktempdir() do tmp
        f(("GIT_OBJECT_DIRECTORY" => tmp, "GIT_ALTERNATE_OBJECT_DIRECTORIES" => objs,
           "GIT_AUTHOR_NAME" => "wl", "GIT_AUTHOR_EMAIL" => "wl",
           "GIT_COMMITTER_NAME" => "wl", "GIT_COMMITTER_EMAIL" => "wl",
           "GIT_AUTHOR_DATE" => "@0 +0000", "GIT_COMMITTER_DATE" => "@0 +0000"))
    end
end

"""What happened to a branch between two of its heads, measured against the
branch it is to be merged into.

Answers `(kind, text, then, now, moved, landed, stood)`: `:diff` or `:range`,
the text to draw, how many commits the pull request had at each end, and how far
the base moved under it; then the gone commits whose patch the base has
([`landed_in`](@ref)), and the commit the old side stood on when that is one of
a `former` base's, `""` when it is its merge base with the base there is now.

Two commands, because a branch moves in two ways and they want different
answers. When the old head is still in the new one's history and the base has
not moved, the push only added commits, and the plain diff between the two trees
is the change to read. Otherwise the commits are different objects - rebased,
amended, or carrying a merge of a base that moved - and `git range-diff` is the
one command that pairs the old commits with the new ones and shows what differs
between each pair.

**The base is what makes the second one readable.** `git range-diff old...new`
measures both sides from the merge base *of the two heads*, which after a rebase
is where the branch originally left the base - so every commit the base gained
in between falls inside the new range and is reported as newly added. Rebasing a
two-commit pull request over ten commits of master reported twelve commits, ten
of them somebody else's, with the one real change last. Measured from `base`
instead, each side is the pull request's own commits as they stood, and the ten
are where they belong: a number in the header.

**The old side has the base it had.** A stacked pull request's base is another
branch, and a rebase rewrites it: the commits of it that the old head stood on
are in no base there is now, so `base..old` has them and they read as commits
the pull request had and lost (julia#63576, 2026-11-09). `former` is the tips
the base has had (`Events.former_bases`), and the old side is what `old` has and none
of them does, nor the base. Reachability, so nothing is recognised by its
likeness to something else: not a base commit changed by its rebase, squashed
or dropped, and not a commit of the pull request's own that the base happens to
have a version of, which is still gone and still says so. What
[`former_under`](@ref) lets through is the rest of the argument.

With no base to measure against - an item no lane gave one, a checkout with no
remote for it, a branch the fetch could not find - the two merge bases collapse
to the merge base of the heads, which is exactly the `old...new` this did before
and the best guess there is.

**And so do they once the base has a head.** A merged pull request's base has
both of them, so each merge base is the head itself and each range is empty -
`old..old`, `new..new` - which `range-diff` refuses outright, `fatal: need two
commit ranges` and its usage after it (julia#63818, 2026-11-07, read before a
last push and merged since). From the heads' own merge base the push that
landed is what it was, commits added to the head you saw. A side still empty
from there is a branch that went back - the new head inside the old - and
`range-diff` has nothing to pair either, so that is the plain diff too.
"""
function branch_moved(path, old, new; base::AbstractString = "",
                      former::Vector{String} = String[])
    old, new = string(old), string(new)
    # Each side is a set - what its head has and the base does not - so it
    # goes to git as `base..head`, never from a merge base this picked: in a
    # criss-cross history there are two, and either one alone lets in the
    # base's commits that only the other reaches. The merge bases are for the
    # one thing a set cannot say, how far the base moved between the two.
    then_ = now_ = moved = 0
    stood, was = "", String[]
    if !isempty(base)
        ob, nb = merge_base(path, base, old), merge_base(path, base, new)
        if !isempty(ob) && !isempty(nb)
            then_, now_ = commits_ahead(path, base, old), commits_ahead(path, base, new)
            was = former_under(path, base, old, new, former)
            if !isempty(was)
                # Of `old` and all of them at once, which is what git takes
                # more than two to mean.
                then_ = commits_beyond(path, old, [String(base); was])
                stood = ob = String(strip(git(path, "merge-base", old, base, was...)))
            end
            moved = commits_ahead(path, ob, nb)
        end
    end
    if then_ > 0 && now_ > 0
        if moved == 0 && is_ancestor(path, old, new)
            return (kind = :diff, text = git(path, "diff", old, new),
                    then = then_, now = now_, moved = 0, landed = String[], stood = "")
        end
        txt = isempty(was) ? git(path, "range-diff", "--no-color", base, old, new) :
              scratch_objects(path) do env
            # `range-diff` takes one commit to leave out on each side, so the
            # bases are one: a merge of them, which has what any of them has.
            all = strip(git(path, "commit-tree", (x for b in [String(base); was] for x in ("-p", b))...,
                            "-m", "every base it had", string(old, "^{tree}"); env))
            git(path, "range-diff", "--no-color", string(all, "..", old), string(base, "..", new); env)
        end
        return (kind = :range, text = txt, then = then_, now = now_, moved = moved,
                landed = landed_in(path, txt, base, old, new), stood = stood)
    end
    if isempty(merge_base(path, old, new))
        # Unrelated histories, or a merge base git will not name. Ranges cannot
        # be built at all here - `..old` is not an empty left-hand side, it is
        # `HEAD..old` - so this hands git the two heads and lets it answer.
        return (kind = :range,
                text = git(path, "range-diff", "--no-color", string(old, "...", new)),
                then = 0, now = 0, moved = 0, landed = String[], stood = "")
    end
    # From the heads' own merge bases, all of them: `new..old` is the old
    # side of `old...new`, `old..new` the new.
    then_, now_ = commits_ahead(path, new, old), commits_ahead(path, old, new)
    if then_ == 0 || now_ == 0
        return (kind = :diff, text = git(path, "diff", old, new),
                then = then_, now = now_, moved = 0, landed = String[], stood = "")
    end
    (kind = :range,
     text = git(path, "range-diff", "--no-color", string(old, "...", new)),
     then = then_, now = now_, moved = 0, landed = String[], stood = "")
end

"""Which of the `former` tips of the base the `old` head stood on, in what the
base there is now has not got: the ones that say something `base` does not.

Not one that has the old head whole. That is not what the pull request was on
but what it went into - a stack folded into its base - and measured from it
there would be no old side. And not one the new head still stands on: the base
was rewritten and this branch not yet rebased, so both sides have the base's old
commits, GitHub lists them as the pull request's, and they pair.

A commit of this pull request's that was moved down into the base's, and then
rewritten there, is the one thing this has wrong: the base did have it, later,
and GitHub does not say from when, so it is the base's and no row.

Two walks whatever the number of tips, and the rest in here: a merge base per
tip was three seconds for julia#43888's forty-three.
"""
function former_under(path, base, old, new, former::Vector{String})
    tips = have_commits(path, unique(former))
    isempty(tips) && return tips
    lost = Set(split(git(path, "rev-list", old, "--not", base, new), '\n'; keepempty = false))
    isempty(lost) && return String[]
    parents = Dict{String,Vector{String}}()
    for l in split(git(path, "rev-list", "--parents", tips..., "--not", base, new), '\n'; keepempty = false)
        c = String.(split(l, ' '))
        parents[c[1]] = c[2:end]
    end
    filter(tips) do f
        seen, todo, on = Set{String}(), [f], false
        while !isempty(todo)
            c = pop!(todo)
            (c in seen || !haskey(parents, c)) && continue
            c == old && return false
            push!(seen, c)
            on |= c in lost
            append!(todo, parents[c])
        end
        on
    end
end

"""The gone commits of a range-diff whose patch is in the base the new head
stands on, as another commit: landed from somewhere else, or by a rebase-merge.

They keep their rows and are only named for what they are. The patch alone, by
`git cherry`, and never an author, date and subject that match: those found a
commit that landed *changed*, and calling that landed hid the part which did not
(2026-12-18). Every merge base is asked, since what one of two reaches the other
need not. What the base gained after the new head left it was not taken from
under this branch, and dropping that was a push.
"""
function landed_in(path, txt::AbstractString, base, old, new)
    gone = String[]
    for l in split(txt, '\n')
        m = match(RANGE_PAIR, l)
        m !== nothing && m[3] == "<" && push!(gone, String(something(m[2])))
    end
    out = String[]
    isempty(gone) && return out
    for nb in merge_bases(path, base, new), l in split(git(path, "cherry", nb, old), '\n')
        # `- <sha>` is one whose patch `nb` has. In full, where the
        # range-diff's shas are cut short.
        startswith(l, "- ") && any(g -> startswith(l[3:end], g), gone) && push!(out, String(l[3:end]))
    end
    unique(out)
end

"""Can the former tips of the base change this answer? Not a plain diff, nor one
where every commit paired unchanged: a commit of the old base's pairs with
nothing, the new one being in the base, or is mistaken for a changed one."""
base_matters(mv) = mv.kind === :range &&
    any(l -> (m = match(RANGE_PAIR, l); m !== nothing && m[3] in ("<", "!")), split(mv.text, '\n'))

"""The whole of a branch at two heads, one against the other, for when pairing
its commits says too little: a squash is one new commit and a list of gone ones,
and a commit changed past recognition is a gone one and a new one. Answers
`(kind, text)`, the text indented as a range-diff's inner diff is.

Which whole depends on whether the base moved under it (`moved`, from
`branch_moved`). If it did not, both heads stand on the same commit and the plain
diff between them is exactly what changed - `:diff`. If it did, that diff is
mostly the base's own commits, and what is wanted is the branch's diff against
its base then beside its diff against its base now - `:range`, a diff of diffs.

`git range-diff` is the one command that draws a diff of diffs well - line
numbers out of the hunk headers, so a hunk the base only moved is not a change -
and it takes only commits. So each side is squashed into one: a commit with
that head's tree on that side's merge base, made with `commit-tree` in
[`scratch_objects`](@ref). A pairing cost of a thousand percent makes the two
pair however little of them is alike, which is the case this is for.

`stood` is what the old side is squashed onto instead of its merge base, when
the base it had is not in the one there is (`branch_moved`) - which is the base
moving even where it only went back, and gained nothing to count in `moved`.
"""
function branch_whole(path, old, new; base::AbstractString = "", moved::Integer = 0,
                      stood::AbstractString = "")
    old, new = string(old), string(new)
    indent(t) = join((string("    ", l) for l in split(rstrip(t, '\n'), '\n')), '\n')
    ob = isempty(base) || (moved == 0 && isempty(stood)) ? "" :
         isempty(stood) ? merge_base(path, base, old) : String(stood)
    nb = isempty(ob) ? "" : merge_base(path, base, new)
    isempty(nb) && return (kind = :diff, text = indent(git(path, "diff", "-M", "--no-color", old, new)))
    scratch_objects(path) do env
        squash(head, on) = strip(git(path, "commit-tree", "-p", on, "-m", "the whole branch",
                                     string(head, "^{tree}"); env))
        x, y = squash(old, ob), squash(new, nb)
        txt = git(path, "range-diff", "--no-color", "--creation-factor=1000",
                  string(ob, "..", x), string(nb, "..", y); env)
        body = [l for l in split(rstrip(txt, '\n'), '\n') if match(RANGE_PAIR, l) === nothing]
        (kind = :range, text = join(body, '\n'))
    end
end

"File contents at a commit, as lines. `nothing` when the path is absent there."
function file_at(path, sha, file)
    try
        split(git(path, "show", string(sha, ":", file)), "\n")
    catch
        nothing
    end
end

# --- the local survey -------------------------------------------------------
#
# What is checked out, and what work exists without a place to be. Two lists
# built from three git invocations per repo plus one per worktree, because a
# list wants every repo at once and per-item shelling does not scale to that -
# it is the same reason `branch` now rides along in `facts.json` rather than
# being asked for one pull request at a time.

"""One local branch, whether or not anything is checked out on it.

`ahead`/`behind` are against its upstream and are both zero when it has none,
which `upstream` being empty is how to tell apart from being in sync. `gone`
is the upstream that was deleted underneath it - a merged pull request's branch
looks exactly like this, so it is the strongest hint the survey has that
something is finished.
"""
Base.@kwdef struct Branch
    repo::String
    name::String
    head::String = ""
    at::String = ""          # committer date of its tip, ISO 8601
    subject::String = ""     # its tip's summary line, which is the best title
                             # an unlanded branch has
    upstream::String = ""
    ahead::Int = 0
    behind::Int = 0
    gone::Bool = false
    worktree::String = ""    # the worktree that has it out, "" for none
end

"""One checked-out worktree.

`branch` is empty on a detached head. `ahead`/`behind`/`upstream` are its
branch's, joined from `branches`, so a detached worktree reports none.
"""
Base.@kwdef struct Worktree
    repo::String
    path::String
    branch::String = ""
    head::String = ""
    at::String = ""
    staged::Bool = false
    unstaged::Bool = false
    upstream::String = ""
    ahead::Int = 0
    behind::Int = 0
    main::Bool = false
end

"""Parse `%(upstream:track)`: `[ahead 3, behind 1]`, `[gone]`, or empty.

Read rather than recomputed, because `for-each-ref` already knows: asking for
the counts instead means a `rev-list` per branch, which is the per-row shelling
this whole file exists to avoid.
"""
function track_counts(s::AbstractString)
    occursin("gone", s) && return (0, 0, true)
    a = match(r"ahead (\d+)", s)
    b = match(r"behind (\d+)", s)
    (a === nothing ? 0 : parse(Int, something(a[1])),
     b === nothing ? 0 : parse(Int, something(b[1])), false)
end

"""Every local branch of one checkout, in one `for-each-ref`.

`worktree` is `%(worktreepath)`, which git answers only for a head that is
attached; a branch mid-rebase has a place too, and `ws` - the worktree list,
handed in by a caller that already has it - is where that answer lives.
"""
function branches(repo::AbstractString, path::AbstractString; ws = worktrees(path))
    wtof = Dict(w.branch => w.path for w in ws if !isempty(w.branch))
    # %09 is a tab: a branch name cannot contain one, and neither can any of the
    # other fields, so nothing here needs escaping. Dates are ISO strict so they
    # sort as strings, and object names are full, to match what `worktree list`
    # reports - shortening is the display's job, not two different lengths here.
    fmt = join(("%(refname:short)", "%(objectname)", "%(committerdate:iso-strict)",
                "%(upstream:short)", "%(upstream:track)", "%(worktreepath)",
                "%(contents:subject)"), "%09")
    out = Branch[]
    for l in split(git(path, "for-each-ref", "--format=" * fmt, "refs/heads"), "\n")
        isempty(strip(l)) && continue
        f = split(l, '\t')
        length(f) < 6 && continue
        ahead, behind, gone = track_counts(f[5])
        push!(out, Branch(; repo = String(repo), name = String(f[1]), head = String(f[2]),
                            at = String(f[3]), upstream = String(f[4]),
                            ahead = ahead, behind = behind, gone = gone,
                            worktree = isempty(f[6]) ? get(wtof, String(f[1]), "") : String(f[6]),
                            subject = length(f) >= 7 ? String(f[7]) : ""))
    end
    out
end

"""What is different from HEAD here: `(staged, unstaged)`.

Two bits rather than one, because a half-staged checkout is a state worth
seeing: it means something was in the middle of being committed, which is not
the same as having been edited and not the same as being clean.

They come straight out of the porcelain's two status columns - `XY` per file,
`X` the index and `Y` the working tree - so a file that is staged and then
edited again sets both, which is exactly what happened to it.

Untracked files do not count. A build tree is full of them and none of them is
work in progress, so counting them would report every checkout dirty forever.
`--no-optional-locks` keeps a read from taking the index lock out from under a
git command the user is running in the same checkout.
"""
function changes(path::AbstractString)
    staged = unstaged = false
    try
        for l in split(git(path, "--no-optional-locks", "status", "--porcelain",
                           "--untracked-files=no"), '\n')
            length(l) >= 2 || continue
            x, y = l[1], l[2]
            x in (' ', '?') || (staged = true)
            y in (' ', '?') || (unstaged = true)
        end
    catch
    end
    (staged, unstaged)
end

"Anything at all different from HEAD, staged or not."
dirty(path::AbstractString) = any(changes(path))

"""
    survey(; withdirty = true) -> (worktrees, branches)

Every registered repo at once. A repo whose folder has gone is skipped rather
than reported, matching `repo_path`; anything that throws inside one repo costs
that repo and not the survey.

`withdirty = false` skips the one `git status` per worktree, which is the only
part that walks a tree - on a checkout the size of julia that is the difference
between instant and noticeable, and a caller drawing a list before the user has
asked about any particular row may want the cheap version first.
"""
function survey(; withdirty::Bool = true)
    ws, bs = Worktree[], Branch[]
    for (name, d) in sort(collect(load_repos()); by = first)
        p = userpath(jstr(d, :worktree, ""))
        isdir(p) || continue
        try
            wts = worktrees(p)
            brs = branches(name, p; ws = wts)
            byname = Dict(b.name => b for b in brs)
            append!(bs, brs)
            for w in wts
                b = get(byname, w.branch, nothing)
                st, un = withdirty ? changes(w.path) : (false, false)
                push!(ws, Worktree(; repo = String(name), path = w.path,
                                     branch = w.branch, head = w.head,
                                     at = b === nothing ? "" : b.at,
                                     staged = st, unstaged = un,
                                     upstream = b === nothing ? "" : b.upstream,
                                     ahead = b === nothing ? 0 : b.ahead,
                                     behind = b === nothing ? 0 : b.behind,
                                     main = w.main))
            end
        catch e
            e isa GitError || rethrow()
        end
    end
    (ws, bs)
end

# --- whose work is this ------------------------------------------------------
#
# `gh pr checkout` leaves someone else's branch in your checkout, and a browser
# that adopted a branch because you opened a terminal in it would quietly claim
# their work. So automatic adoption asks one question first: is there a commit
# of yours on this branch?

"""Has every commit on `branch` already landed in its base?

The only signal a local branch has that its work is over. A pull request is told
by GitHub; a branch that was rebased and merged keeps no other trace of it, and
`--is-ancestor` is true however the work got there - merge, squash or rebase.
"""
function merged_here(path::AbstractString, branch::AbstractString; base = nothing)
    isempty(branch) && return false
    b = base === nothing ? default_base(path) : base
    (b === nothing || isempty(b)) && return false
    try
        git(path, "merge-base", "--is-ancestor", branch, b)
        true
    catch
        false
    end
end

"The branch `HEAD` is on in `path`, or `\"\"` when it is detached."
head_branch(path::AbstractString) =
    try; strip(git(path, "symbolic-ref", "--quiet", "--short", "HEAD")); catch; ""; end

"""The local `branch`'s upstream as `<remote>/<branch>`, or `\"\"` when it has
none - the branch's own word for which remote copy it is a copy of. The bare
name, since `@{u}` is a suffix for a branch name and not for a ref."""
upstream_of(path::AbstractString, branch::AbstractString) =
    try
        strip(git(path, "rev-parse", "--abbrev-ref", string(branch, "@{u}")))
    catch
        ""
    end

"""What a session is tagged with for the branch its copy is on: the branch,
the branch a rebase or bisect will return to when the head is detached for
one (`returning_branch`), and `@` for a head detached on purpose. The same
answer `worktrees` gives for the copy, with the one difference that a plain
detached head is a word and not an empty string - so that a tag that *is*
empty can mean what it did before there was one: nothing known.
"""
function place_branch(path::AbstractString)
    b = head_branch(path)
    isempty(b) || return b
    b = returning_branch(path)
    isempty(b) ? "@" : b
end

"""Is `path` the top of a checkout git knows? Not a folder that is gone, nor
one whose worktree was pruned from under it - and not one such that happens to
be inside another checkout, where git answers with *that* one's branch."""
is_checkout(path::AbstractString) =
    try; wtkey(strip(git(path, "rev-parse", "--show-toplevel"))) == wtkey(path)
    catch e; e isa GitError || rethrow(); false; end

"Does `rev` name something in this repo?"
has_rev(path::AbstractString, rev::AbstractString) =
    try; git(path, "rev-parse", "--verify", "--quiet", string(rev, "^{commit}")); true
    catch; false; end

"""What a branch is measured against: the default branch, if one can be found.

`origin/HEAD` is the real answer and is often simply absent - it is only set by
`clone`, and a repo added as a second remote or fetched into never gets one -
so the usual names are tried after it. `nothing` when none of them exists, which
is a refusal to guess rather than a fallback to the whole history: with no base
every commit on the branch counts, and the guard would pass for anything.
"""
function default_base(path::AbstractString)
    try
        r = strip(git(path, "symbolic-ref", "--short", "--quiet", "refs/remotes/origin/HEAD"))
        isempty(r) || return String(r)
    catch
    end
    for c in ("origin/master", "origin/main", "master", "main")
        has_rev(path, c) && return c
    end
    nothing
end

"""What GitHub says `repo` merges into - `main`, `master`, `julia-release/21.x` -
as the corpus last heard it from one of the repository's pull requests
(`itemmeta` writes it), or `nothing` before any has been looked at.

The one authority on the name. A checkout's `origin/HEAD` is set by `clone`
and by nothing after - not `fetch`, not `remote set-url` - so it names a
branch of whatever repository the remote pointed at *then*: an llvm checkout
whose `origin` had been JuliaLang's fork still said `julia-main` months after
the url moved to llvm's, and every branch in it was measured from 132,528
commits back (2026-10-15). `default_base` is the guess for a repository no
pull request of which has been seen.
"""
repo_default_key(repo::AbstractString) = string("repodefault:", lowercase(String(repo)))

function repo_default(repo::AbstractString)
    hit = cache_get(repo_default_key(repo), CACHE_KEEP[])
    hit === nothing && return nothing
    v = hit[1]
    v isa AbstractString && match(REF_OK, v) !== nothing ? String(v) : nothing
end

"""The revision a branch of `repo` in `path` is measured against: the
checkout's copy of the branch GitHub says is the default (`base_ref`), or,
for a repository GitHub has not been asked about, the checkout's own guess
(`default_base`). `nothing` when there is nothing to measure against - a
default GitHub named that the checkout has no copy of is that, not a reason
to fall back to a guess the name has already overruled."""
function base_rev(path::AbstractString, repo::AbstractString)
    d = repo_default(repo)
    d === nothing && return default_base(path)
    r = base_ref(path, repo, d)
    isempty(r) ? nothing : r
end

"""The strings that mean *you* to git, for matching a commit's authorship.

Git identity is per checkout and has nothing to do with the GitHub login, so
both go in: `user.email` and `user.name` from the repo itself, plus the login
and the address GitHub hands out for it. The login is matched as a *substring*
of an email, which is what makes `1234567+login@users.noreply.github.com` count.
"""
function git_ids(path::AbstractString, login::AbstractString = "")
    ids = String[]
    for k in ("user.email", "user.name")
        try
            v = strip(git(path, "config", "--get", k))
            isempty(v) || push!(ids, String(v))
        catch
        end
    end
    isempty(login) || append!(ids, [String(login), string(login, "@users.noreply.github.com")])
    unique(lowercase.(ids))
end

"""Is any commit on `branch`, but not on its base, yours?

Authored or co-authored: a commit you wrote with someone else is still work you
did, and the trailer is the only record of that. Bounded at `limit` commits,
because this runs on a keystroke and a branch that far from its base is not one
you are about to be surprised to own.

False when the base cannot be found, when git fails, or when there is nothing on
the branch at all - every uncertainty refuses, because this only ever *grants*
adoption automatically and the explicit route is always still there.
"""
function mine_on_branch(path::AbstractString, branch::AbstractString, ids;
                        base = nothing, limit::Int = 200)
    (isempty(branch) || isempty(ids)) && return false
    b = base === nothing ? default_base(path) : base
    (b === nothing || isempty(b)) && return false
    out = try
        git(path, "log", "-n", string(limit), "--format=%an%x1f%ae%x1f%b%x1e",
            string(b, "..", branch))
    catch
        return false
    end
    for rec in split(out, '\x1e'; keepempty = false)
        fs = split(rec, '\x1f')
        length(fs) >= 2 || continue
        name, email = lowercase(strip(fs[1])), lowercase(strip(fs[2]))
        any(i -> i == name || occursin(i, email), ids) && return true
        length(fs) >= 3 || continue
        for l in split(fs[3], '\n')
            startswith(lowercase(strip(l)), "co-authored-by:") || continue
            any(i -> occursin(i, lowercase(l)), ids) && return true
        end
    end
    false
end
