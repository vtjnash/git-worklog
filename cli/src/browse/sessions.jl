# Programs, drawn in a pane: `$EDITOR` on a note, a shell, an agent. This file
# decides *what to run and where*; `paneview.jl` draws it and forwards the keys.

"""Open this item's checkout in VS Code - and, given `at = (file, line)`, that
file at that line in it: the diff of it under `d` or `p`, the file alone
elsewhere.

The checkout is [`item_checkout`](@ref)'s answer, the same one `t` reads, so
the two cannot disagree about where an item's work is.

**The file at a line** is `code --goto <folder> <file>:<line>`. The folder is
still on the command line: that opens the file in the window whose workspace
the folder is, making the window when there is none, where `--goto
<file>:<line>` alone would land it in whichever window was last active. Not
`--reuse-window`, for the same reason. A file the diff names that is not in
the checkout - deleted by the pull request, or a checkout behind its head -
opens the folder instead and says so, rather than an untitled buffer under
that name.

**The diff at a line** cannot be said on `code`'s command line: `--diff` takes
two files and drops the line `--goto` parsed, and there is no `--command`. So
it is a url to the `worklog` extension in `vscode/`, `--open-url
vscode://vtjnash.worklog/diff?...`, with the refs [`diff_refs`](@ref) picks -
when that extension is installed in the VS Code `code` reaches, which is
asked once per launch. Without it the file opens at the line, and the status
says what is missing.
"""
function open_editor(it::Item, at::Union{Nothing,Tuple{String,Int}} = nothing;
                     mode::Symbol = :comments, items = Item[])
    target, branch = item_checkout(it; items)
    target === nothing && return :needs_repo
    fw = forwards!()
    code, why = code_cli(fw)
    isempty(code) && return why
    where = string(target, isempty(branch) ? "" : string(" (", branch, ")"))
    cmd, said = `$code $target`, string("opened ", where)
    if at !== nothing
        file, line = at
        full = joinpath(target, file)
        left, right = mode in (:diff, :pushed) && isfile(full) ?
                      diff_refs(it, target, mode) : ("", "")
        if !isempty(left) && has_worklog_ext(code, fw.env)
            q = ["root" => target, "path" => full, "line" => string(line), "left" => left]
            isempty(right) || push!(q, "right" => right)
            scheme, flag = code_kind(code)
            url = string(scheme, "://vtjnash.worklog/diff?",
                         join((string(k, "=", urlenc(v)) for (k, v) in q), "&"))
            cmd = `$code $flag $url`
            said = string("opened the diff of ", file, ":", line, " in ", where)
        elseif isfile(full)
            cmd = `$code --goto $target $(string(full, ":", line))`
            said = string("opened ", file, ":", line, " in ", where,
                          isempty(left) ? "" : " \u00b7 no worklog extension in VS Code, see vscode/")
        else
            said = string("opened ", where, " \u00b7 no ", file, " in it")
        end
    end
    launch_code(cmd, fw, said)
end

"""The `code` to run and, when there is none, why: `(path, "")` or `("", why)`.

The same `code` and the same socket a pane is handed, for the same reason:
this process's own are only as fresh as its launch, and a reconnect since then
left them pointing at nothing.
"""
function code_cli(fw)
    "VS Code" in fw.gone && return ("", "no live VS Code to open it in")
    code = joinpath(rundir(), "bin", "code")
    (islink(code) && !("code" in fw.gone)) || (code = something(Sys.which("code"), ""))
    isempty(code) ? ("", "`code` is not on PATH") : (code, "")
end

"Run `cmd` - a `code` command line - without waiting on it, and say `said`."
function launch_code(cmd::Cmd, fw, said::AbstractString)
    try
        run(pipeline(addenv(cmd, fw.env...); stdout = devnull, stderr = devnull);
            wait = false)
    catch e
        return "could not launch code: " * first(sprint(showerror, e), 80)
    end
    String(said)
end

"""Open a page on github.com, for a row whose page is all there is of it -
a notice. Through `code --openExternal` where `code` is the server's (a
Remote-SSH terminal, whose browser is on the far side), else the desktop's
own opener where there is a display to open it on, else copied - the link
has to reach a browser somehow, and `y` is the last resort anyway."""
function open_web(term, url::AbstractString)
    fw = forwards!()
    code, _ = code_cli(fw)
    if !isempty(code) && last(code_kind(code)) == "--openExternal"
        return launch_code(`$code --openExternal $url`, fw, string("opened ", url))
    end
    opener = Sys.isapple() ? Sys.which("open") :
             (haskey(ENV, "DISPLAY") || haskey(ENV, "WAYLAND_DISPLAY")) ? Sys.which("xdg-open") :
             nothing
    if opener !== nothing
        try
            run(pipeline(`$opener $url`; stdout = devnull, stderr = devnull); wait = false)
            return string("opened ", url)
        catch
        end
    end
    clip(term, url)
    string("copied ", url, " \u00b7 nothing here to open it in")
end

"""Open commit `sha` of this item's checkout in VS Code: every file it
changed, against its first parent, in one editor - what GitHub's page for
the commit is. `o` on a commit in a list of them, a push in the thread or a
pair of a range-diff.

`code`'s command line has no way to say it, so it is the `worklog`
extension's second verb, `vscode://vtjnash.worklog/commit?root=&sha=`.
Without the extension the checkout opens, and the status says what is
missing - the same fallback as a diff line's.

A commit the checkout lacks is fetched, the one round trip, as `o` on a diff
line fetches the head: the commits in a push are the pull request's own, and
by the pull request's ref or by sha is where they are.
"""
function open_commit(it::Item, sha::AbstractString; items = Item[])
    target, branch = item_checkout(it; items)
    target === nothing && return :needs_repo
    fw = forwards!()
    code, why = code_cli(fw)
    isempty(code) && return why
    where = string(target, isempty(branch) ? "" : string(" (", branch, ")"))
    short = first(sha, 8)
    if !has_worklog_ext(code, fw.env)
        return launch_code(`$code $target`, fw,
                           string("opened ", where, " \u00b7 no worklog extension in VS Code for ",
                                  short, ", see vscode/"))
    end
    have = have_commit(target, sha) ||
           (it.number > 0 && ensure_commit!(target, sha, it.number;
                                            remote = remote_for(target, it.repo)))
    have || return string("no commit ", short, " in ", target, ", and it could not be fetched")
    scheme, flag = code_kind(code)
    url = string(scheme, "://vtjnash.worklog/commit?root=", urlenc(target),
                 "&sha=", urlenc(sha))
    launch_code(`$code $flag $url`, fw, string("opened ", short, " in ", where))
end

"""The two sides of the diff `o` opens, as refs `git` in `target` resolves:
`(left, right)`, `right` empty for the working tree, `left` empty when there
is nothing to diff against.

Under `d` the left is what GitHub's diff is against, the merge base of the
pull request's base and its head - measured locally against `HEAD` when the
checkout is on the branch, against the head GitHub reports otherwise - or the
base ref itself when that cannot be measured. Under `p` it is the head you
last read, which `e` wrote and the pane just diffed from.

The right side is the working tree when the checkout is on the pull
request's branch, because that is the copy being edited. On any other
branch the working tree has the wrong file, so it is the head as GitHub has
it - fetched when the checkout lacks it, the one round trip here, since
without that commit there is no right side at all. *The pull request's*
branch, not the one [`item_checkout`](@ref) came back with: a session
tagged with the item answers with its own worktree's branch, which is the
main checkout on `master` as often as not - and [`on_branch`](@ref)'s word
for whether the copy is on it, so a copy on gh's `<owner>/master` edits
its working tree.

The base is not fetched: a key press does not wait on the network for a
base that is only ever too old, which is what `base_ref` is for.
"""
function diff_refs(it::Item, target::AbstractString, mode::Symbol)
    branch = pr_branch(it)
    tr = Tracking(target)
    onbranch = !isempty(branch) &&
               any(w -> wtkey(w.path) == wtkey(target) && on_branch(it, w, tr), worktrees(target))
    head = onbranch ? "HEAD" : head_sha(it)
    onbranch || isempty(head) ||
        ensure_commit!(target, head, it.number; remote = remote_for(target, it.repo))
    right = onbranch ? "" : head
    left = if mode === :diff
        ref = base_ref(target, it.repo, it.base)
        isempty(ref) || isempty(head) ? ref :
            let mb = merge_base(target, ref, head); isempty(mb) ? ref : mb end
    else
        something(done_head(it.url), "")
    end
    (left, isempty(left) ? "" : right)
end

"""Whether the VS Code `code` reaches has the `worklog` extension - asked once
per `code` per launch, since `--list-extensions` is a round trip through its
socket, and an install is a thing done once. By the binary the link resolves
to, since the link is re-pointed at every launch and the answer is the
binary's."""
const HAS_WORKLOG_EXT = Dict{String,Bool}()
function has_worklog_ext(code::AbstractString, env)
    get!(HAS_WORKLOG_EXT, code_real(code)) do
        out = try
            read(pipeline(addenv(`$code --list-extensions`, env...); stderr = devnull), String)
        catch
            ""
        end
        any(==("vtjnash.worklog"), lowercase.(strip.(split(out, '\n'))))
    end
end

"The binary behind the `code` link, or the path as given when it resolves to nothing."
code_real(code::AbstractString) = try realpath(code) catch; String(code) end

"""What the `code` behind the link is: `(scheme, flag)` - the url scheme its
VS Code answers to, and the option that hands it a url.

Both are in the path the link resolves to and nowhere cheaper. The product
names the scheme: `.vscode-server-insiders/` or `Code - Insiders.app` is
`vscode-insiders://`, `VSCodium` is `vscodium://`. And the *server's* CLI -
`bin/remote-cli/code`, the one a terminal under Remote-SSH has, which talks
to the window over `VSCODE_IPC_HOOK_CLI` - spells the option `--openExternal`
(`server.cli.ts`); the desktop's is `--open-url`, and each drops the other's
as unknown and would open a file named after the url.
"""
function code_kind(code::AbstractString)
    p = lowercase(code_real(code))
    scheme = occursin("insiders", p) ? "vscode-insiders" :
             occursin("codium", p) ? "vscodium" : "vscode"
    (scheme, occursin("remote-cli", p) ? "--openExternal" : "--open-url")
end

"""The terminal answered `OSC 11 ?` with `colour`: every pane of ours gets it,
so that a child asking the same question - nvim, for `'background'` - hears
the terminal's answer from tmux (`mux_bg!`)."""
terminal_bg!(colour::AbstractString) =
    mux_bin() === nothing || mux_bg!(SESSION_PREFIX, colour)

"""The editor to open a note in: `\$VISUAL`, then `\$EDITOR`, then `vi`.

The same order `less` resolves for its own `v`, which is where the key comes
from.
"""
noteeditor() = let e = get(ENV, "VISUAL", get(ENV, "EDITOR", ""))
    isempty(e) ? "vi" : e
end

"""Edit this item's note in a real editor, and keep whatever comes back.

The note is where a thought about an item goes - what to check, what to ask,
the prompt being drafted for an agent. It was reachable only by leaving the
browser and running `wl note`, which is enough friction that it went unused.

A file and `\$EDITOR`, rather than a text field of our own: notes run to
paragraphs, they are worth keeping in a form that can be pasted, and the
composer already showed that a homegrown editor is a lot of keybindings to
reinvent badly. `less` binds `v` for exactly this and this borrows the key.

An unchanged file writes nothing, so opening a note to read it cannot
accidentally rewrite `local.toml`, and an emptied one clears the note rather
than storing a blank.
"""
function edit_note(st::BState, it::Item, ctrl)
    path = joinpath(mktempdir(), string(replace(it.ref, '/' => '-', '#' => '-'), ".md"))
    before = it.note
    prevtouch = touched_at(it.url)
    write(path, isempty(before) ? "" : before)
    note = NoteEdit(st, it, path, String(before),
                    prevtouch === nothing ? nothing : String(prevtouch))

    # In a pane, beside the thread, the same as `t` and `T`. Taking the whole
    # screen for it was the odd one out: the note is nearly always *about* what
    # is on the other half, and writing it with the thread hidden meant leaving
    # the editor to check what it said.
    if mux_bin() !== nothing
        target = something(first(item_checkout(it)), ROOT)
        name = mux_name(SESSION_PREFIX, basename(rstrip(String(target), '/')), "", string(it.number); kind = :note)
        # Never resumed, unlike a shell: this one is bound to a temp file that
        # holds the note as it was when the key was pressed, so an editor left
        # over from a previous `v` would be writing into a stale copy.
        mux_kill(name)
        fw = forwards!()
        ok, err = mux_start(name, target, string(noteeditor(), " ", shquote(path));
                            set = fw.env, pipe = SESSION_PREFIX)
        ok || return err
        mux_tag!(name; worktree = target, kind = :note, item = it.ref, url = it.url)
        relist!(ctrl)
        v = pane_view(name, string("note  ", it.ref), ctrl)
        if v === nothing
            # Still there means the attach really failed. Gone means it ended
            # behind us, server and all, and the note is taken anyway rather
            # than thrown away with it.
            mux_alive(name) || return adopt_note!(note)
            mux_kill(name)
            return "could not attach to " * name
        end
        pane_sync!(v, ctrl)
        if v.child.exited == 0
            # The editor finished before we got there - which one configured
            # to write and exit does every time - and the note is taken
            # rather than thrown away for having been quick, with no pane
            # left to clear: there is nothing in it to read.
            closeview!(v)
            return adopt_note!(note)
        end
        # Taken back by the pane when the editor exits - or at once, by this
        # second sync, where it has already failed and its screen says why.
        v.note = note
        pane_sync!(v, ctrl)
        push_place!(ctrl, v)
        return "editing the note — it is saved when the editor exits" * gone_suffix(fw.gone)
    end

    # No multiplexer: hand over the whole terminal, which is what this did
    # before there was anywhere else to put it.
    ok = suspend(ctrl) do
        try
            # Through a shell, and with the path as an argument rather than
            # interpolated: `$EDITOR` is a command line, not a program, and it
            # is routinely one with arguments and quotes in it - `code --wait`,
            # `emacsclient -a "" -c`. Splitting it on spaces mangles those.
            run(`sh -c $(string(noteeditor(), " \"\$1\"")) sh $path`)
            true
        catch e
            logerror!(e, catch_backtrace(), "edit_note")
            false
        end
    end::Bool
    ok || return string("could not run ", noteeditor())
    adopt_note!(note)
end

"""Single-quote for a shell, the only quoting that needs no other escaping.

A temp path has no spaces today, but `\$EDITOR` is handed to a shell either way
and a path that is not quoted is a path that is one `mktempdir` away from being
two arguments.
"""
shquote(s::AbstractString) = string("'", replace(String(s), "'" => "'\\''"), "'")

"""A note being edited in a pane: what `adopt_note!` needs to take it back
once the editor exits, which the pane does (`pane_sync!`)."""
struct NoteEdit
    st::BState
    it::Item
    path::String
    before::String
    prevtouch::Union{Nothing,String}
end

adopt_note!(n::NoteEdit) = adopt_note!(n.st, n.it, n.path, n.before, n.prevtouch)

"""Take whatever the editor left in `path` and make it the item's note.

Shared by both routes into the editor, and the reason `v` can be asynchronous
at all: the pane calls this when the child exits, the full-screen path calls it
when the editor returns, and neither has to know which.
"""
function adopt_note!(st::BState, it::Item, path, before, prevtouch)
    after = try
        strip(read(path, String))
    catch
        return "the note could not be read back"
    end
    after == strip(before) && return "note unchanged"
    set_fields(it.url, ["note" => isempty(after) ? nothing : String(after)])
    # The pane reads the note off the item, so the item has to carry it before
    # the next refresh rewrites the item list. Found by url rather than by the
    # cursor: with the editor in a pane the selection can have moved on by the
    # time this runs. In both lists, since `st.items` is rebuilt out of `st.all`
    # by the next thing that refilters - and a note that survived until then
    # only to vanish is worse than one that never appeared.
    now = with(it; note = String(after))
    for v in (st.items, st.all)
        i = findfirst(x -> x.url == it.url, v)
        i === nothing || (v[i] = now)
    end
    # The row carries the note as well as the file, both ways, for the reason
    # it was rewritten above.
    push_undo!(st, Undo(string("note ", it.ref), it.url, () -> begin
        set_fields(it.url, ["note" => isempty(before) ? nothing : before])
        set_touched(it.url, prevtouch)
        replace_item!(st, with(now; note = String(before)))
    end; keys = ["touched"],
         redo = () -> begin
             set_fields(it.url, ["note" => isempty(after) ? nothing : String(after)])
             replace_item!(st, now)
         end))
    isempty(after) ? "note cleared" : "note saved"
end

"""The session for this worktree and kind, or `nothing`.

A session's identity is the tags it carries: the worktree, which is the resource
actually being shared, and the kind, since a shell and an agent in one checkout
are two different things. `kind` comes back from tmux as the string it was set
with.

Matched here rather than with a tmux filter expression: a path can contain the
characters a format string is made of, and a comma in a checkout's name would
otherwise quietly match nothing. By `wtkey`, as the worktree list files them:
one spelling that differs is a second session in the same place.
"""
function mux_find(worktree::AbstractString, kind::Symbol, rows = session_list())
    want, k = wtkey(worktree), String(kind)
    for r in rows
        r.kind == k && !isempty(r.worktree) && wtkey(r.worktree) == want && return r
    end
    nothing
end

"""Hand the browser the sessions as they are once this process has re-tagged
one. Whose a session is is its tag, and the item pane's `running` block reads
it (`sessions_changed`); the pipe hears a pane retitled and not a tag written,
so a tag written here is said here. One listing, adopted on the next wake."""
function relist!(ctrl)
    st = beside_of(ctrl)
    st === nothing || (st.relisted = session_list())
    nothing
end

"""Find or start the session of `kind` in `target`, and show it.

One path for both kinds, because a session of either is a *place*: the shell in
a checkout is the shell in that checkout whoever asked for it, and an agent can
be cleared and pointed at something else as easily as a shell can be `cd`-ed.
So both are renamed to whatever item was last opened on them, and both are
re-tagged with it.

Keyed on the worktree and not on the item, which is what lets the same session
be reached from a row in the item list and from a row in the worktree list -
`ref` and `num` only decide what it is *called* and what it is tagged with, and
a worktree that has no pull request simply passes neither.

What differs between the kinds is only what gets run when there is nothing
there yet - which needs a folder to run it in, and is the one thing refused
when that is gone. A session already there is entered whatever became of the
place: its program is running, and its tags and what is on its screen are
all there is left of the work.

`before` is shell text to run in the session ahead of that - a checkout
the answer to a question asked for ([`checkout_session!`](@ref),
[`make_checkout!`](@ref)) - staged by [`staged`](@ref). It is for a session
this starts: one already there has its program running, and nothing can be
put in front of that, so a caller with one to run looks first
(`mux_find`) and runs it here when the session stands. The session is then
tagged with `branch` as the answer named it, since the copy is not on it
yet when the tag is written: the tag is the branch the last answer was
about, which is what rule 2 of `item_worktree` reads it as.
"""
function enter_session(target::AbstractString, branch::AbstractString,
                       ref::AbstractString, num::AbstractString, url::AbstractString,
                       title::AbstractString, ctrl, kind::Symbol, mkcmd;
                       ask::Bool = kind === :agent, before::AbstractString = "",
                       prompt::AbstractString = "")
    mux_bin() === nothing && return no_mux()
    rows = session_list()
    found = mux_find(target, kind, rows)
    # Already looking at it. `^]t` and `^]T` reach here from inside a pane -
    # which is how a shell gets to the agent on the same item and back - and the
    # press that names the kind already showing would otherwise open a second
    # view onto one session and leave two `^]q`s between here and the browser.
    # Asked before the rename below, because that is what makes the name on the
    # view and the name on the session the same string.
    top = isempty(ctrl.stack) ? nothing : last(ctrl.stack)
    if found !== nothing && top isa PaneView && top.child.name == found.name
        return string("already in ", found.name)
    end
    if found === nothing && !isdir(target)
        return string(basename(rstrip(String(target), '/')), " is gone, and no ",
                      kind === :agent ? "agent" : "shell", " is running in it")
    end
    # A new agent is told what to do before it starts, and the rest of this
    # is the answer's: see `AgentPromptView`.
    if found === nothing && ask
        push_view!(ctrl, AgentPromptView(isempty(ref) ? basename(rstrip(String(target), '/')) : ref,
            (cmd, said) -> (tell!(ctrl, enter_session(target, branch, ref, num, url, title, ctrl, kind,
                                                      (_, _) -> cmd; ask = false, before,
                                                      prompt = said)); nothing)))
        return ""
    end
    name = mux_name(SESSION_PREFIX, basename(rstrip(String(target), '/')), branch, num; kind = kind)
    # Re-pointed whether the session is new or resumed: a resumed one was
    # handed the links at its start, and this is what puts a live socket under
    # them. What is handed over is for the new one.
    fw = forwards!()
    if found === nothing
        # The first session of ours, perhaps: the pipe is up from before its
        # child starts, which is what has the terminal's background on the
        # pane when the child asks, until the last one ends (`watch_sessions!`).
        ok, err = mux_start(name, target, staged(before, mkcmd(target, branch), kind; prompt);
                            set = fw.env, pipe = SESSION_PREFIX)
        ok || return err
    else
        mux_rename(found.name, name)
    end
    # The url as well as the ref: the ref is what the pane says, the url is
    # what the marks are keyed by, and an agent's bell is read as one. The
    # branch is the copy's as of now, read off git and not off the caller
    # (`place_branch`: a caller's word for it is a row that may have gone
    # stale, or the branch it *asked* gh for when gh chose another name) -
    # re-tagged on every entry, so it is always the branch the last answer
    # was about, and a copy on some other branch next time is one that has
    # moved since (`item_worktree`, rule 2). With a checkout still to run
    # in the pane, the answer's own word for the branch: git's is the one
    # the copy is leaving. And the caller's where the place is no checkout
    # any more, since git there has none to give.
    on = isempty(before) && is_checkout(target) ? String(place_branch(target)) : String(branch)
    mux_tag!(name; worktree = target, kind = kind, item = ref, url = url, branch = on)
    # And on the item's other sessions here: the answer was about the place,
    # not the kind, so the agent left in this copy is told the branch the
    # shell was just put back on, or an old answer of its would say the copy
    # has moved when it is this entry that moved it back.
    for r in rows
        (!isempty(ref) && r.item == ref && wtkey(r.worktree) == wtkey(target) &&
         r.name != name && (found === nothing || r.name != found.name)) || continue
        mux_tag!(r.name; branch = on)
    end
    # Taken over: the session was another item's, and is this one's from
    # here on - theirs has nothing running now. Not a refusal, the session
    # is yours to redirect, but the conversation in it is about something
    # else until you say otherwise, and it has to be said where it stays
    # in view: a `T` on an item whose `running` block was empty landed in
    # another item's agent and read as its own (2026-09-22). So the pane's
    # title carries whose it was for as long as this entry lasts, and the
    # report leads with it.
    taken = found !== nothing && !isempty(found.item) && !isempty(ref) && found.item != ref
    relist!(ctrl)
    v = pane_view(name, taken ? string(title, "  \u00b7 was ", found.item, "'s") : title, ctrl)
    v === nothing && return "could not attach to " * name
    pane_sync!(v, ctrl)
    push_place!(ctrl, v)
    # Its child has already exited - at once, a command not found, or since
    # it was last looked at: the pane shows the screen it went on, and the
    # footer's word for that is the report, not `started` or `back in`.
    v.child.exited === nothing || return v.child.status
    said = if found === nothing
        string("started ", name)
    elseif taken
        string("took over ", found.item, "'s ", kind === :agent ? "agent" : "shell",
               " in ", basename(rstrip(String(target), '/')), " \u00b7 it is ",
               isempty(ref) ? "untagged" : string(ref, "'s")," now")
    else
        string("back in ", name)
    end
    # And what the pane will not find, said now rather than by `git push`.
    said * gone_suffix(fw.gone)
end

"""The session's command when something runs ahead of it: `before`, then
`cmd` in its place, or the user's shell when `before` refused.

`&&` and not `;`, because a checkout that failed is a copy on the branch
it was on, and an agent started on it anyway would be told nothing - the
status row that used to say `could not check out` is written before the
pane has run a word. So the failure keeps the pane: a shell, where the file
in the way gets dealt with and gh's complaint is above the prompt, and for
`T` a line saying that this is a shell and not the agent, and then the
`prompt` the agent was to start on, if one was typed: it was asked for
before the checkout ran, and the box it was typed into has gone, so the
pane is the one place left it can be copied from. Printed with `%s`, so
a `%` or a backslash in it is the user's and not printf's. A `cmd` that is
not there at all still ends the pane with the shell's word for it, as
before: `exec` failing takes the non-interactive shell with it.

One `sh -c`, because `mux_start` hands the whole line to `standalone`,
whose `env` prefix reaches only the first command of a list; wrapped, the
forwards reach the checkout and the program both.
"""
function staged(before::AbstractString, cmd::AbstractString, kind::Symbol;
                prompt::AbstractString = "")
    isempty(before) && return String(cmd)
    sh = shquote(get(ENV, "SHELL", "/bin/sh"))
    said = isempty(prompt) ? "" :
        string("printf 'wl: what the agent was to do:\\n\\n%s\\n\\n' ", shquote(prompt), "; ")
    fallback = kind === :agent ?
        string("{ printf '\\nwl: the checkout failed, so this is a shell and not the agent\\n'; ",
               said, "exec ", sh, "; }") :
        string("exec ", sh)
    string("sh -c ", shquote(string(before, " && exec ", cmd, " || ", fallback)))
end

"""What `t` and `T` have to say, put where it can be read.

The browser's status row, as every key reports - and the pane's own footer
when a pane is on top, because the report that matters most arrives just as
the pane covers the row it used to land on: `started …`, `checking out …`,
`fast-forwarded …`, and the `no live ssh agent` suffix, all of which
are about the session that has just opened. The footer holds it the way it
holds `^]?`, until the next prefix command. A report with no pane on top -
a chooser, a refusal - reads off the browser's row as before.
"""
function report_session!(st, ctrl, r)
    s = r isa String ? r : ""
    st.status = s
    v = isempty(ctrl.stack) ? nothing : last(ctrl.stack)
    v isa PaneView && !isempty(s) && (v.child.status = s)
    nothing
end

"""The same, for an item: its worktree is where its session lives.

`item_worktree` answers where when it can, and this goes there without a word.
When it cannot - no worktree on the branch and no session already on the item -
the answer is the user's, so a chooser is pushed and the session opens from its
callback. That is why `say` exists: the string this returns is only the answer
for the route that did not ask, and the asked route has to report much later,
after this call has already come back.

Asked once, not once per press: opening the session tags it with the item, and
that tag is rule 2 next time.

`items` is the list the browser has, for [`branch_owner`](@ref): what tells a
copy on another branch from a copy on another *item's* branch. What
`item_worktree` looked up on the way - the pull request's branch, the mux
rows - goes down with the answer, so one press is one look at each.
"""
function enter_session(it::Item, ctrl, kind::Symbol, mkcmd, say = _ -> nothing;
                       items = Item[])
    mux_bin() === nothing && return no_mux()
    r = item_worktree(it; items)
    p = r.path              # a local, so the test narrows it
    p === nothing && return :needs_repo
    r.ask && return ask_checkout(it, ctrl, kind, mkcmd, say; items, pr = r.pr, rows = r.rows)
    item_session!(it, (path = p, branch = r.branch, main = r.main), r.pr,
                  ctrl, kind, mkcmd, say; items, rows = r.rows)
end

"""Open the item's session in a checkout that has been settled on - after two
looks at what is there.

The first is the branch: `w.branch` is the copy's, and when the item is a
pull request on another one ([`on_branch`](@ref) - by what the branch
follows as well as its name, so a copy on gh's `<owner>/master` is on the
pull request from `master`) the session is about to open on the wrong branch
([`checkout_offer`](@ref)). The second, when the branch is the right one, is
whether it is behind where the item is ([`update_offer`](@ref)). Both are
asked exactly when the place is new to the item: nothing of the item's
running there yet, or a copy `picked` by hand from the chooser or typed as a
path. Going back to a copy where the item already has a session is not - it
was looked at when that opened, and `n` there was an answer, not a thing to
say again on every `^]q`, or for the other kind: the shell and the agent
share the one copy, and an answer that held for one and not the other would
have the copy moved from under the one still running. (Considered per kind
once, 2026-09-22, for a `t` that "was not asked again" - which turned out to
be a copy in use by another item's agent, taken over without enough of a
word; the word is what changed, below.) An answer is about the place *as it
was*, though: a copy that has since moved off the branch it was
answered on - parked at `master` or detached to mark it free, or checked out
on another item's branch - is not the item's place any more (rule 2's
exceptions), so the next `t` goes back through the chooser and both looks,
whatever was answered before. Things move between one session and the next,
and a question is cheaper than a shell on the wrong branch.

A question reports through `say`, long after this has returned `""`; the
route that had nothing to ask reports through the return value.

`w` is the copy - a row of `worktrees`, or anything with its `path`, `branch`
and `main` - and `pr` the pull request's own branch, both handed down from
whoever looked them up rather than asked again here; `rows`, the mux rows,
the same.
"""
function item_session!(it::Item, w, pr::AbstractString, ctrl, kind::Symbol, mkcmd,
                       say = _ -> nothing; picked::Bool = false, items = Item[], rows = nothing)
    # Read once for both looks: each asks whether the copy is on the item's
    # branch, and `on_branch`'s answer is two `git` calls a look otherwise.
    tr = isempty(w.branch) ? Tracking() : Tracking(w.path)
    q = checkout_offer(it, w, pr, ctrl, kind, mkcmd, say; picked, items, rows, tr)
    q === nothing || return q
    q = update_offer(it, w, pr, ctrl, kind, mkcmd, say; picked, rows, tr)
    q === nothing || return q
    session_in!(it, w.path, w.branch, ctrl, kind, mkcmd)
end

"""The other look before a session opens: the copy is on the item's branch,
and the branch here is behind where the item is. Ask whether to fast-forward
it - or `nothing`, when there is nothing to ask.

Where the item *is* is the head the lanes reported for a pull request, and
the branch's upstream for an adopted branch; a head not here yet is fetched
(`ensure_commit!`, off `refs/pull/N/head`, objects only).
Behind alone is not the question, though - `branch_included` is: a branch
that once had those commits and was rewound was moved on purpose, and gets
no offer; one that never had them was left behind by a push from somewhere
else, which is the case for a word. Two words, by whether the branch has
commits of its own: none, and `y` fast-forwards it (`git merge --ff-only`,
which a changed file in the way refuses - the session opens anyway, with
git's words first); some, and the branches have diverged unseen, which is
said on the status line and left to the shell, since a rebase is nobody's
to run but the user's. And [`lease_note`](@ref)'s line, when it has one: a
branch somebody else pushed to is the branch a lease is about.

Asked when the place is new to the item, which is the checkout question's
rule too ([`item_session!`](@ref) says when that is).

Only when `HEAD` is the branch itself. A copy detached for a rebase or a
bisect reports the branch it will return to, and a fast-forward there would
move the detached head under the rebase and leave the branch where it was.
"""
function update_offer(it::Item, w, pr::AbstractString, ctrl, kind::Symbol, mkcmd, say;
                      picked::Bool = false, rows = nothing, tr = nothing)
    mux_bin() === nothing && return nothing
    (isempty(pr) || isempty(w.branch)) && return nothing
    tr === nothing && (tr = Tracking(w.path))
    on_branch(it, w, tr) || return nothing
    if !picked && !isempty(it.ref)
        rows === nothing && (rows = session_list())
        any(r -> session_of(r, it, w.path), rows) && return nothing
    end
    # The branch as it is named *here*, which is the pull request's under
    # gh's name or ours as often as under its own; every git question below
    # is about the local one.
    target, b = String(w.path), String(w.branch)
    head_branch(target) == b || return nothing
    tip, at = if it.is_pr
        isempty(it.head) && return nothing
        have_commit(target, it.head) ||
            ensure_commit!(target, it.head, it.number; remote = remote_for(target, it.repo)) ||
            return nothing
        (it.head, string(it.ref, "'s head"))
    else
        at = upstream_of(target, b)
        isempty(at) && return nothing
        u = try
            strip(git(target, "rev-parse", "--verify", "--quiet", string(b, "@{u}")))
        catch
            return nothing
        end
        isempty(u) && return nothing
        (String(u), at)
    end
    is_ancestor(target, tip, "refs/heads/" * b) && return nothing
    branch_included(target, b, tip) && return nothing
    lag = branch_lag(target, b, tip)
    lag === nothing && return nothing
    name = basename(rstrip(target, '/'))
    if lag.ahead > 0
        r = session_in!(it, target, b, ctrl, kind, mkcmd)
        return string(b, " has ", lag.ahead, " commit", lag.ahead == 1 ? "" : "s",
                      " not in ", at, ", and is ", lag.behind, " behind it",
                      r isa String && !isempty(r) ? string(" \u00b7 ", r) : "")
    end
    rows === nothing && (rows = session_list())
    # The copy's facts under a label each, then what `y` runs, then the
    # lease's warning, each set apart: see `checkout_offer`.
    notes = Any[noterow("behind", string(lag.behind, " commit", lag.behind == 1 ? "" : "s",
                                         " behind ", at, ", pushed from somewhere else")),
                taken_note(it, target, kind, rows)..., status_preview(target)...,
                [noterow("y runs", "git merge --ff-only")],
                lease_note(target, it.repo, b)]
    push_view!(ctrl, ConfirmView(
        string("Fast-forward ", b, " in ", name, "?"), notes,
        ["yY" => () -> say(fastforward_session!(it, target, b, tip, ctrl, kind, mkcmd)),
         "nN" => () -> say(session_in!(it, target, b, ctrl, kind, mkcmd))];
        hint = "y fast-forwards \u00b7 n goes in as it is \u00b7 esc cancels"))
    ""
end

"""The rows for a question about opening a session in the copy at `target`:
whose sessions are running there already, when they are another item's
(`taken_in`), and that going in takes the one of this `kind` over. None, with
nothing of anybody else's there.

`owner` is the item the copy's branch is, which the row above already names:
its sessions are said by their kind alone, since a question that named the
same pull request on two rows running had a reader looking for the second one.
"""
function taken_note(it::Item, target::AbstractString, kind::Symbol, rows;
                    owner::AbstractString = "")
    theirs = taken_in(it, target, rows)
    isempty(theirs) && return String[]
    k = kind === :agent ? "agent" : "shell"
    kindof(r) = r.kind == "agent" ? "agent" : "shell"
    byitem = Dict{String,Vector{String}}()
    for r in theirs
        push!(get!(byitem, r.item, String[]), kindof(r))
    end
    parts = [string(ref == owner ? "" : string(ref, "'s "), join(sort(unique(ks); rev = true), " and "))
             for (ref, ks) in sort!(collect(byitem); by = first)]
    out = [noterow("running", join(parts, ", "))]
    any(r -> kindof(r) == k, theirs) &&
        push!(out, noterow("", string("going in takes the ", k, " over")))
    out
end

"""Whether the mux row `r` is a session of the item's in the copy at `path`,
of either kind - the one that says the questions about opening a session
there have been answered ([`item_session!`](@ref))."""
session_of(r, it::Item, path) = r.item == it.ref && wtkey(r.worktree) == wtkey(path)

"""`y` to the question above: fast-forward `branch` in `target` to `tip`, then
open the session there. A merge that fails - a changed file in the way - still
opens the session, with git's complaint ahead of the pane's own report, for
[`checkout_session!`](@ref)'s reason."""
function fastforward_session!(it::Item, target::AbstractString, branch::AbstractString,
                              tip::AbstractString, ctrl, kind::Symbol, mkcmd)
    try
        git(target, "merge", "--quiet", "--ff-only", tip)
    catch e
        e isa GitError || rethrow()
        r = session_in!(it, target, branch, ctrl, kind, mkcmd)
        return string("could not fast-forward ", branch, ": ", oneline(first(e.msg, 120)),
                      r isa String && !isempty(r) ? string(" \u00b7 ", r) : "")
    end
    r = session_in!(it, target, branch, ctrl, kind, mkcmd)
    r isa String ? string("fast-forwarded ", branch, " \u00b7 ", r) : r
end

"""Open the item's session in `target`, on whatever branch it is on, and touch
the item: the unconditional half of [`item_session!`](@ref), and what its
question's answers come back to."""
function session_in!(it::Item, target::AbstractString, branch::AbstractString,
                     ctrl, kind::Symbol, mkcmd; before::AbstractString = "")
    # What was on top before, and not how tall the stack was: a pane *replaces*
    # the place it was opened from, so the depth can be the same on both sides
    # of a session that opened perfectly well.
    was = isempty(ctrl.stack) ? nothing : last(ctrl.stack)
    r = enter_session(target, branch, it.ref, string(it.number), it.url,
                      string(kind === :agent ? "agent  " : "", it.ref,
                             isempty(branch) ? "" : string("  ", branch)),
                      ctrl, kind, mkcmd; before)
    # Only once there is something to work in - the pane being on the stack is
    # what says so, rather than the shape of the message. Opening a shell or an
    # agent on an item is the strongest signal of work there is, stronger than
    # any amount of reading it, which is why the clock has a hand in a view that
    # does no reading at all.
    (!isempty(ctrl.stack) && last(ctrl.stack) !== was) && touch!(it.url)
    r
end

"""Ask whether to check the pull request out where its session is about to
open, when the copy is on some other branch - or `nothing`, when there is
nothing to ask: no branch, the right branch already, or a place that is not
new to the item ([`item_session!`](@ref) says when that is).

The question shows what is checked out there before anything is done to it,
which is the look `t` used to skip: the branch the copy is on and, when it is
another item's, whose ([`branch_owner`](@ref)) - that is a copy that was
*reused*, and the thing to do is more often `w` than `y`; then `git status`
([`status_preview`](@ref)), since a changed file is what a checkout trips on
and what would be carried across. Three answers, each a key reached for on
purpose: `y` checks it out there and goes in ([`checkout_session!`](@ref)) -
`gh pr checkout` for a pull request, `git checkout` for an adopted branch,
which is here by definition and is nobody's to fetch; `n` goes in as it is,
which is the scratch copy an agent was left in; `w` opens the chooser, which
is where a reused copy is given up. Anything else is no shell at all. A last
line for a pull request when `push.useForceIfIncludes` is off
([`lease_note`](@ref)): `y`'s gh refreshes the lease `--force-with-lease`
reads, and so does the user's own gh, so the line is about the setting.

`y`'s fetch runs in the pane, ahead of the shell or the agent
([`checkout_session!`](@ref)): the pane opens at once, with gh's progress on
it. It used to hold the browser until the fetch landed, the way `p` does
for its base.

`w`, `pr`, `rows` and `tr` are [`item_session!`](@ref)'s, the rows listed
here when it had none - and only when there is something to look for: a copy
`picked` is asked whatever is running in it, and an item with no ref has no
session anywhere, whatever an untagged shell's empty tag says (rule 2 has the
same guard).
"""
function checkout_offer(it::Item, w, pr::AbstractString, ctrl, kind::Symbol, mkcmd, say;
                        picked::Bool, items, rows = nothing, tr = nothing)
    mux_bin() === nothing && return nothing
    isempty(pr) && return nothing
    target, wbranch = String(w.path), String(w.branch)
    tr === nothing && (tr = Tracking(target))
    on_branch(it, w, tr) && return nothing
    if !picked && !isempty(it.ref)
        rows === nothing && (rows = session_list())
        any(r -> session_of(r, it, target), rows) && return nothing
    end
    name = basename(rstrip(target, '/'))
    owner = branch_owner(it, w, branch_index(items), tr)
    rows === nothing && (rows = session_list())
    # Three paragraphs: the copy as it is - its branch and whose, what is
    # running in it, its head and its changes - under a label each; what `y`
    # runs; and the lease's warning, when there is one. The item the branch
    # is is named once, on the branch's row, and the sessions under it go by
    # their kind.
    notes = Any[noterow("now on", isempty(wbranch) ? "a detached head" :
                                  string(wbranch, owner === nothing ? "" :
                                                  string(" \u00b7 ", owner.ref, "'s"))),
                taken_note(it, target, kind, rows;
                           owner = owner === nothing ? "" : owner.ref)...,
                status_preview(target)...,
                [noterow("y runs", it.is_pr ? string("gh pr checkout ", it.number) :
                                              string("git checkout ", pr))],
                it.is_pr ? lease_note(target, it.repo, pr) : String[]]
    push_view!(ctrl, ConfirmView(
        string("Check out ", pr, " in ", name, "?"), notes,
        ["yY" => () -> say(checkout_session!(it, target, pr, ctrl, kind, mkcmd)),
         "nN" => () -> say(session_in!(it, target, wbranch, ctrl, kind, mkcmd)),
         # `w` is *where*, not back: `t` on an item whose rules picked a copy
         # asks this straight away, so the chooser it opens may be one the
         # reader has never seen, and `b` or backspace would name a place they
         # were not. Backspace would also read as cancel beside "esc cancels".
         "wW" => () -> say(ask_checkout(it, ctrl, kind, mkcmd, say; items, pr))];
        hint = "y checks it out \u00b7 n goes in as it is \u00b7 w another place \u00b7 esc cancels"))
    ""
end

"""`y` to the question above: check `branch` out in `target`, then open the
session there. `branch` is the question's, so it is not asked of GitHub a
second time for a row from before the field existed.

A pull request's branch is looked for here first ([`pr_branch_here`](@ref)),
the way a new worktree's is: a name this repository has that is *not* the
pull request's is handed to gh under a name of its own, `pr<N>/<branch>`,
since gh handed the taken name fetches the pull request into the branch
that is in the way. And the branch the copy is on afterwards is read off git,
not assumed: gh picks a name of its own for a fork's branch that collides
with the project's default, and the session's tag and the report are about
the branch that is there.

The checkout runs in the pane, first, with the shell or the agent after it
([`staged`](@ref)): the pane opens at once and gh's fetch is on its screen,
where it used to hold the whole browser. One that fails leaves the pane a
shell on the branch the copy was on, with git's or gh's complaint above the
prompt: a shell is where the file in the way gets dealt with, and refusing
the shell for it would leave nowhere to. A `T` failing the same way is a
shell too, and says so, rather than an agent on a branch it was not asked
for. The session is named and tagged for the branch the answer asked for;
the branch the copy is *on* is read off git at the next entry, as always.

Unless a session of the kind is there already - another item's, to be
taken over, or this item's in a copy picked by hand - which is resumed,
not started, with its program running: then the checkout runs here first,
as every checkout did until 2026-10-26, and the report is the result -
`checked out`, or `could not check out` with the complaint, and the
session opened either way on whatever branch the copy is on.
"""
function checkout_session!(it::Item, target::AbstractString, branch::AbstractString,
                           ctrl, kind::Symbol, mkcmd)
    line, want = if it.is_pr
        as = pr_branch_here(target, it, branch) === :taken ?
             string("pr", it.number, "/", branch) : ""
        (pr_checkout_line(target, it, branch; as), isempty(as) ? branch : as)
    else
        (string("git checkout ", shquote(branch)), branch)
    end
    if mux_find(target, kind) === nothing
        r = session_in!(it, target, want, ctrl, kind, mkcmd; before = line)
        return r isa String ? string("checking out ", want, " there first \u00b7 ", r) : r
    end
    try
        run_line(target, line)
    catch e
        e isa GitError || rethrow()
        r = session_in!(it, target, String(place_branch(target)), ctrl, kind, mkcmd)
        return string("could not check out ", want, ": ", oneline(first(e.msg, 120)),
                      r isa String && !isempty(r) ? string(" \u00b7 ", r) : "")
    end
    now = head_branch(target)
    isempty(now) && (now = want)
    r = session_in!(it, target, now, ctrl, kind, mkcmd)
    r isa String ? string("checked out ", now, " \u00b7 ", r) : r
end

"""[`checkout_pr_line`](@ref) for `it` in the checkout at `target`, with the
rebuild from its sha for when its branch is gone from the remote.

Which remote gh fetches the head from is the one question: the head
repository's, when it is a remote here - the project's own for a branch of
the project's, and a fork that was added as one - since that is the one gh
fetches by name. A fork that is no remote here gh fetches as
`refs/pull/N/head`, which no deletion takes away, so there is nothing to
rebuild and no rebuild is offered: a failure there is something else. The
sha is fetched from the project's remote, which serves every pull request's
head. A row with no head sha has nothing to rebuild from.
"""
function pr_checkout_line(target::AbstractString, it::Item, branch::AbstractString;
                          as::AbstractString = "")
    isempty(it.head) && return checkout_pr_line(it.url; as)
    hr = lowercase(isempty(it.head_repo) ? it.repo : it.head_repo)
    rs = try remote_repos(target) catch; Dict{String,String}() end
    rem = remote_for(target, hr)
    lowercase(get(rs, rem, "")) == hr || return checkout_pr_line(it.url; as)
    checkout_pr_line(it.url; as, gone = (rem, String(branch), String(it.head),
                                         remote_for(target, it.repo)))
end

"""A checkout, as an option in the list of places this item could be worked on.

The first line is the place: the copy's name and the branch it is on, which is
what tells two copies of one repository apart, and `main` for the one every
other was made from. Under it a line for each session running there - its kind,
in the colour that says whether it is waiting on you (`session_mark`), the
item it was opened on - `#62452` for one of this repository, the whole ref for
one of another - and what its pane is titled (`title_words`) - so the reason to
pick a row, or not to, is a sentence and not a column of letters. Picking the
row re-points those sessions at this item, which is what `enter_session` does
with every session it resumes; the other item then has nothing running on it.

Each on a line of its own, so nothing is cut to make room for the rest: a
phrase hung off the end of one row was cut at "age" or "she" on every row that
had one, and a title after the marks at the first few words.
"""
function checkout_option(w, rows, repo::AbstractString)
    here = [r for r in rows if !isempty(r.worktree) && wtkey(r.worktree) == wtkey(w.path)]
    stem = string(last(split(String(repo), '/')), '#')
    short(ref) = startswith(ref, stem) ? chop(ref; head = length(stem) - 1, tail = 0) : ref
    lines = [rowcat(rowpad(basename(rstrip(String(w.path), '/')), 26), "  ",
                    rowpad(rowmid(isempty(w.branch) ? "(detached)" : w.branch, 38), 38), "  ",
                    w.main ? "main" : "")]
    for (kind, _) in SESSION_LETTERS, r in here
        Symbol(isempty(r.kind) ? "shell" : r.kind) === kind || continue
        parts = Styled[]
        isempty(r.item) || push!(parts, row(short(r.item)))
        words = session_words(r, kind)
        isempty(words) || push!(parts, words)
        push!(lines, "    " * session_mark(r, rpad(String(kind), 5)) *
                     (isempty(parts) ? "" : "  " * join(parts, " \u00b7 ")))
    end
    join(lines, '\n')
end

"""Ask which checkout to work in, then work in it.

Every worktree of the repo, main first as git lists them, and a last row that
makes a new place. Nothing is pre-selected on the user's behalf: this is only
reached when neither the branch nor a running session said where the work is,
and picking the main checkout by default is exactly the guess that made the
answer wrong often enough to be worth asking about.

`pr` is the pull request's branch and `rows` the mux rows, from a caller that
has them; each is looked up once here otherwise, and handed on from here.
"""
function ask_checkout(it::Item, ctrl, kind::Symbol, mkcmd, say; items = Item[],
                      pr::AbstractString = pr_branch(it), rows = nothing)
    repo = repo_path(it.repo)
    repo === nothing && return :needs_repo
    ws = worktrees(repo)
    # A new name, not `rows` again: the callback below captures it, and a
    # captured variable that is assigned is boxed.
    rs = rows === nothing ? session_list() : rows
    opts = Tuple{Styled,Any}[(checkout_option(w, rs, it.repo), w.path) for w in ws]
    push!(opts, ("+ a new worktree …", ""))
    push_view!(ctrl, ChooseView(
        string(kind === :agent ? "Agent for " : "Shell for ", it.ref),
        "where to work · the last row makes a place",
        opts,
        p -> begin
            if isempty(String(p))
                say(ask_worktree_for(it, ctrl, kind, mkcmd, say; items, pr))
            else
                i = findfirst(w -> w.path == p, ws)
                w = i === nothing ? (path = String(p), branch = "", main = false) : ws[i]
                say(item_session!(it, w, pr, ctrl, kind, mkcmd, say;
                                  picked = true, items, rows = rs))
            end
        end))
    ""
end

"""Ask where to put a new worktree for this item, and open the session in it.

The prefill is the same suggestion the branch list makes - beside the main
checkout, named for the branch - and the main checkout's own path when the item
has no branch to check out, since then the only thing "a new place" can honestly
offer is somewhere already on disk.

A path that is already a worktree of this repo is taken as a choice of that
worktree rather than an error, which is what makes typing a path a way of
reaching one that the list drew off the bottom.
"""
function ask_worktree_for(it::Item, ctrl, kind::Symbol, mkcmd, say;
                          seed = "", note = "", items = Item[],
                          pr::AbstractString = pr_branch(it))
    repo = repo_path(it.repo)
    repo === nothing && return "no local checkout registered for " * it.repo
    dest = !isempty(seed) ? String(seed) :
           isempty(pr) ? main_worktree(repo) : worktree_dest(repo, pr)
    push_view!(ctrl, PromptView(
        string("New worktree for ", it.ref),
        isempty(note) ? string("where to check ",
                               isempty(pr) ? "it" : pr,
                               " out · ", it.repo, " is at ", repo) : note,
        at -> say(make_checkout!(it, ctrl, kind, mkcmd, say, at; items, pr)); initial = dest))
    ""
end

"""Make the place the prompt named, and open the session there.

A branch this repository has, when it is the pull request's
([`pr_branch_here`](@ref)), is checked out as a worktree of it
(`add_worktree!`) - made off the remote's copy when that is the only one
here, said by its full name so two remotes carrying it is not a refusal. One
it has not - a fork's, before anything fetched it - is made detached
(`add_worktree_detached!`) and checked out by `gh` in the pane, ahead of the
shell or the agent ([`checkout_pr_line`](@ref)), which is what a pull
request from a fork always needed and this used to refuse with `invalid
reference`. One it has only the *name* of - a fork's `master`, when this
checkout has its own - is gh's too, under a name of its own,
`pr<N>/<branch>`, since gh handed the head's name would fetch the pull
request into the branch that is already here. A worktree under that name is
found by its session (rule 2) and not by its branch (rule 1), which is the
price of not touching `master`. An adopted branch is here by definition, and
is git's.

Git's failure re-opens the prompt with what was typed still in it and git's
own complaint above it: every way git fails here is a path that wants
correcting - the directory exists, its parent does not, the branch is
checked out somewhere else. gh's is the pane's, as [`checkout_session!`](@ref)
says: the worktree stands, detached, with a shell in it.
"""
function make_checkout!(it::Item, ctrl, kind::Symbol, mkcmd, say, at::AbstractString;
                        items = Item[], pr::AbstractString = pr_branch(it))
    repo = repo_path(it.repo)
    repo === nothing && return "no local checkout registered for " * it.repo
    want = wtkey(abspath(expanduser(String(at))))
    for w in worktrees(repo)
        wtkey(w.path) == want &&
            return item_session!(it, w, pr, ctrl, kind, mkcmd, say; picked = true, items)
    end
    isempty(pr) &&
        return string(it.ref, " has no branch to check out · pick a worktree that exists")
    branch = pr
    found = :none
    dest = try
        found = it.is_pr ? pr_branch_here(repo, it, pr) :
                has_rev(repo, "refs/heads/" * pr) ? :local : :none
        if found === :local
            add_worktree!(repo, pr, at)
        elseif found === :remote
            # Off the remote-tracking ref, which `pr_branch_here` has just
            # brought up to date when it had to; without one at all, gh's
            # checkout sets the tracking up as git would have.
            rem = string("refs/remotes/", remote_for(repo, it.repo), "/", pr)
            if has_rev(repo, rem)
                add_worktree!(repo, pr, at; from = rem)
            else
                found = :gh
                add_worktree_detached!(repo, at)
            end
        elseif found === :taken
            branch = string("pr", it.number, "/", pr)
            add_worktree_detached!(repo, at)
        elseif it.is_pr
            add_worktree_detached!(repo, at)
        else
            return string("no branch ", pr, " here to check out")
        end
    catch e
        e isa GitError || rethrow()
        ask_worktree_for(it, ctrl, kind, mkcmd, say;
                         seed = at, note = oneline(first(sprint(showerror, e), 200)), items, pr)
        return ""
    end
    # A worktree git made goes through the same look as any other landing,
    # and is offered the fast-forward when the branch is behind the pull
    # request. One for gh to fill is where the pull request will be, and gh
    # runs in its pane: the `--branch` is the name chosen above when the
    # head's own is taken, and gh's choice otherwise.
    r = if found in (:local, :remote)
        item_session!(it, (path = dest, branch = branch, main = false), pr, ctrl, kind, mkcmd,
                      say; picked = true, items)
    else
        r = session_in!(it, dest, branch, ctrl, kind, mkcmd;
                        before = pr_checkout_line(dest, it, pr;
                                                  as = found === :taken ? branch : ""))
        r isa String ? string("checking out ", branch, " there first · ", r) : r
    end
    r isa String && !isempty(r) ? string("made ", dest, " · ", r) : r
end

"""Where this repository has the pull request's `branch`, if it has it at all:
`:local`, `:remote` (on the project's remote only, which `git worktree add`
can make a local one from), `:taken` when it has a branch of that name that
is *not* the pull request's, and `:none`.

Names are not distinctive: a fork's pull request is from its `master` as
often as not, and checking the project's own `master` out under that name
would put a worktree on the wrong branch that rule 1 then swears by. The
head sha the lanes reported is what says: the branch here is the pull
request's when that commit is on it - ahead of it too, since unpushed work of
yours is still yours.

A local branch the head is *not* on is not yet a stranger's: it is as often
your own - rewound from the head on purpose, or pushed from another machine
since - and three things tell the two apart. The branch's own reflog first
(`branch_included`): a branch that once contained the head was moved off it
deliberately, and is yours without a word to the network. Its upstream next
(`upstream_of`): a branch set up to track the project's copy of the name is
a copy of it by its own declaration, which outlasts a head the lanes saw
before a force-push from elsewhere. Then the project's copy of the branch
itself, since a fork's `master` is on no branch of the project's: the
remote-tracking ref as it stands, and failing that brought up to date
(`fetch_base!`, one round trip; what that moves is [`lease_note`](@ref)'s
subject). A branch of your own that has moved is still `:local`, and a
worktree on it is where the fast-forward is offered ([`update_offer`](@ref));
only a name that the project's own copy disowns is `:taken`. A row with no
head sha (old, or made by a poll) is taken at its name, which is the old rule.

All of that is about the *project's* copy of the name, and it holds only for
a pull request from the project. For one from a fork (`head_repo`, when the
row has it) the project's `master` is not the answer however the local one
tracks it - a fork's pull request from `master` was `:local` by the upstream
rule, and `git worktree add` then refused with `master is already checked
out` - so a local branch of that name is the pull request's only when the
head is on it, its reflog held the head, or it tracks the fork itself
(`branch_tracks`, which is what gh's checkout leaves); otherwise `:taken`.
And a name the fork's pull request has that is here on no branch is `:none`,
never `:remote`: the project's remote-tracking ref of it is somebody else's.
"""
function pr_branch_here(repo::AbstractString, it::Item, branch::AbstractString)
    r = remote_for(repo, it.repo)
    loc, rem = "refs/heads/" * branch, string("refs/remotes/", r, "/", branch)
    hasloc = has_rev(repo, loc)
    # Whether the project's copy of the name can be the pull request's at
    # all: only when the pull request is from the project. A fork's `master`
    # is not `origin/master`, whatever the local `master` tracks, and a
    # worktree made from it would be rule 1's answer for a stranger's pull
    # request for as long as it stood.
    ours = isempty(it.head_repo) || lowercase(it.head_repo) == lowercase(it.repo)
    (hasloc || (ours && has_rev(repo, rem))) || return :none
    # A local branch that tracks the fork the pull request is from is the
    # pull request's by its own declaration, as one tracking the project's
    # copy is below - gh's checkout of a fork's branch is set up so.
    if hasloc && !ours && !isempty(it.head_repo)
        lowercase(branch_tracks(repo, branch)) == lowercase(it.head_repo) && return :local
    end
    isempty(it.head) && return hasloc ? (ours ? :local : :taken) : :remote
    on(ref) = has_rev(repo, ref) && is_ancestor(repo, it.head, ref)
    hasloc && (on(loc) || branch_included(repo, branch, it.head)) && return :local
    ours || return :taken
    # The branch's own word: one set up to track the project's copy of the
    # name is a copy of it by declaration, whatever a head the lanes last saw
    # says - a force-push from elsewhere since then is still yours.
    (hasloc && upstream_of(repo, branch) == string(r, "/", branch)) && return :local
    on(rem) && return hasloc ? :local : :remote
    (fetch_base!(repo, it.repo, branch) === :fetched && on(rem)) && return hasloc ? :local : :remote
    :taken
end

"""One agent `T` can start: `[agent]` itself, or an `[[agent.list]]` entry.
`kind` is the program's name, `args` its flags, `command` a whole line instead
([`agent_cmd`](@ref) says how they combine). All three empty is `[agent]`'s
own, so a list can name it beside the others without spelling it out."""
struct Agent
    name::String
    kind::String
    command::String
    args::String
end

function Agent(e::AbstractDict)
    kind, c, args = (String(get(e, k, "")) for k in ("kind", "command", "args"))
    Agent(String(get(e, "name", agent_words(kind, c, args, "claude"))), kind, c, args)
end

"An entry that names nothing of its own: it is `[agent]`'s."
isdefault(a::Agent) = isempty(a.kind) && isempty(a.command) && isempty(a.args)

"`[agent]` as the agent `T` runs with no list, and as every blank entry."
default_agent(cfg = config()) = Agent(get(cfg, "agent", Dict{String,Any}()))

"""What an agent runs, in a few words, for a name it was not given and for the
picker beside the one it was: the command or the kind, and the args - `dflt`
where the kind is unsaid, and nothing at all for a blank entry when `dflt` is
`""`."""
agent_words(kind, command, args, dflt = "") =
    strip(string(isempty(command) ? (isempty(kind) ? dflt : kind) : command, " ", args))
agent_words(a::Agent, dflt = "") = agent_words(a.kind, a.command, a.args, dflt)

"""What to run for `T`, as a shell command line.

Through the shell rather than as a bare name, because `claude` is more often a
shell alias or a function than a file on `PATH` - and a name looked up with
`Sys.which` was refused before it was ever tried.

Both halves of `-ic` are load-bearing, and each was got wrong once:

- **`-i`, or the alias is not even defined.** A non-interactive bash reads no
  `.bashrc` (only `\$BASH_ENV`), and - separately - has `expand_aliases` *off*,
  so setting `BASH_ENV` is not enough on its own either. Two reasons, and `-i`
  is the one thing that answers both. zsh is the same shape: `.zshrc` is read
  when it is interactive and not otherwise.
- **No `exec`, or the alias is defined and still not used.** Aliases are
  expanded in command position only, so in `exec claude` the command is `exec`
  and `claude` is its argument - never looked up. (The documented escape is an
  alias whose value ends in a space, which is why `alias sudo='sudo '` is a
  thing people write.) Dropping `exec` costs nothing here: tmux follows the
  foreground process group, so `#{pane_current_command}` still says `claude`
  and not `bash`.

`--settings` carries [`AGENT_SETTINGS`](@ref) - the JSON itself, not the path
([`agent_settings`](@ref)) - and it goes on the alias's line rather than into
the user's own settings: it is only wanted under a pane, and `claude` run from
a terminal is not to ring a bell into it every turn.

What rides on the line is the [`Agent`](@ref)'s to say. Its `kind` is the
program - `claude` unless it says otherwise - and is what goes in the `-ic`
string, so an alias of that name resolves; `claude` is the one kind that takes
`--settings`, since the hooks are its syntax and another agent has no use for
them. Its `args` go after that and before the prompt, verbatim, in the inner
shell's syntax - `--worktree-rw`, not a second copy of the shell wrapper and
the settings read: a flag is the common want, and spelling the whole line for
one flag is a second definition to drift. Its `command`, when set, overrides
the lot - the shell, the kind, the settings - and is the honest answer for
anything this cannot guess: a wrapper script, an agent that is not a name. An
alias is a convenience for a person typing, and asking one program to read
another program's interactive configuration is a long way round. `args` and
the prompt still follow it.
"""
function agent_cmd(a::Agent = default_agent(), prompt::AbstractString = "")
    isdefault(a) && (a = default_agent())
    p = isempty(prompt) ? "" : string(" ", shquote(prompt))
    r = isempty(a.args) ? "" : string(" ", a.args)
    isempty(a.command) || return string(a.command, r, p)
    # Inside the `-ic` string, where the program is: after it, the args and
    # the prompt would be the shell's `\$0`, `\$1` and not the agent's.
    kind = isempty(a.kind) ? "claude" : a.kind
    j = kind == "claude" ? agent_settings() : ""
    string(shquote(get(ENV, "SHELL", "/bin/sh")), " -ic ",
           shquote(string(kind, isempty(j) ? "" : string(" --settings ", shquote(j)), r, p)))
end

"""The agents `T` offers: `[[agent.list]]` in the config, in its order, the
first the one a prompt starts on - or, with no list, `[agent]` alone."""
function agent_list(cfg = config())
    out = Agent[Agent(e) for e in get(get(cfg, "agent", Dict{String,Any}()), "list", Any[])
                if e isa AbstractDict]
    isempty(out) && push!(out, default_agent(cfg))
    out
end

"""What the agent is to do, asked before it starts: the prompt goes on its
command line as the last argument (`agent_cmd`), so the first turn is under
way by the time the pane is. `↵` starts it, with nothing typed too - an
agent waiting to be told is what `T` was before this asked; `tab` picks
which agent, from `agent_list`; escape starts nothing.

Only for a session that is new. One that is running is entered as it is,
since what it is doing was said when it started.
"""
mutable struct AgentPromptView <: View
    li::LineInput
    agents::Vector{Agent}
    pick::Int
    onstart::Any             # (command line, prompt) -> Nothing; not called when cancelled
    AgentPromptView(li::LineInput, agents, pick, onstart) = new(li, agents, pick, onstart)
end

function AgentPromptView(what::AbstractString, onstart; agents = agent_list())
    v = AgentPromptView(LineInput("", string("what should the agent do in ", what, "?");
                                  hint = string("↵ starts it · tab picks the agent · ",
                                                "^w word · esc cancel")),
                        agents, 1, onstart)
    agent_title!(v)
end

agent_title!(v::AgentPromptView) =
    (getfield(v, :li).title = string("Start ", v.agents[v.pick].name); v)

render(v::AgentPromptView, w::Int, h::Int) = TermInput.render(getfield(v, :li), w, h)
viewcursor(v::AgentPromptView, w::Int, h::Int) = TermInput.caret(getfield(v, :li), w, h)
onpaste!(v::AgentPromptView, s::AbstractString, ::Controller) =
    (TermInput.paste!(getfield(v, :li), s); :ok)

function handle!(v::AgentPromptView, k::Int, ctrl::Controller)
    if k == 9
        length(v.agents) > 1 || (getfield(v, :li).status = "one agent in [[agent.list]]"; return :ok)
        push_view!(ctrl, ChooseView("Agent", "the next one starts from here",
            Tuple{String,Any}[(string(a.name, isempty(agent_words(a)) ? "" :
                                      string("  · ", agent_words(a))), i)
                              for (i, a) in enumerate(v.agents)],
            i -> (v.pick = i; agent_title!(v); nothing); numbered = true,
            selected = v.pick))
        return :ok
    end
    TermInput.handle!(getfield(v, :li), k) === :ok && return :ok
    if k in (13, 10)
        # Closed before the session opens and not after: a pane is a place,
        # and `push_place!` closes the place under it only when no dialog is
        # on top - with this still there, the pane the agent was asked from
        # stayed under the new one.
        pop_view!(ctrl, v)
        said = strip(submission(getfield(v, :li)))
        v.onstart(agent_cmd(v.agents[v.pick], said), said)
        return :pop
    elseif k == 27 || k == C_G
        return :pop
    end
    :ok
end

"""Say `s` on whatever is on top, where a status is read: the pane's footer,
the list's, the worktree list's. For an answer that arrives after the call
that asked has returned - the session an `AgentPromptView` starts."""
function tell!(ctrl, s)
    s isa AbstractString || return false
    for v in Iterators.reverse(ctrl.stack)
        tell!(v, s) && return true
    end
    false
end
tell!(::View, ::AbstractString) = false
tell!(v::BState, s::AbstractString) = (v.status = String(s); true)

"""The hooks, as the one JSON string `--settings` is handed - or `""` when the
file cannot be read, and `T` runs `claude` bare rather than not at all.

Inline and not the path, because the path is not the same everywhere the
agent runs. `claude` is as often a sandbox as a binary: one that mounts the
item's worktree and its own config directory and nothing else, so this
checkout is not there, and `~/.claude` is `/root/.claude` inside and
`/home/you/.claude` outside - one name in two places, and `--settings` expands
no `~` (measured, 2.1.277: `Settings file not found: ~/...`). A copy under
`~/.claude/wl` would still be at two paths; a hard link would come apart at
the next checkout, which writes a new inode. The contents have no path.
Minified, so the command line and `ps` carry one line of it.
"""
function agent_settings()
    try
        json_dumps(JSON.parse(read(AGENT_SETTINGS, String)))
    catch e
        logerror!(e, catch_backtrace(), "agent settings")
        ""
    end
end

"""What the agent in a pane is told to do at the end of every turn: ring.

A pane's screen is read back as text, and a program that has stopped and one
that is thinking look the same in it. `claude` has no flag that says which,
but it has hooks, and `--settings` takes a file of them for one launch: the
`Stop` hook fires as the turn ends, and a permission prompt is the other way a
turn stops on you. Each rings the terminal bell, which tmux keeps as the
window's bell flag until somebody attaches - a seen bit the server holds, that
`session_list` reads back as `bell` and the worktree list draws. No socket,
no listener, nothing for the hook to find: the pane it is in is the whole of
the channel.

The hook runs under `/bin/sh` in a session of its own, with no controlling
terminal - `/dev/tty` is `No such device or address` (measured, 2.1.277) - so
it rings its parent's stdout, which is `claude`'s, which is the pane's:
`/proc/\$PPID/fd/1`, a link that resolves to the open file whatever `/dev`
says. That last part is the point: a sandboxed `claude` has a `/dev/pts` of
its own, in which the pane's pty from outside has no name - `ps -o tty=`
answers `?` for it (seen 2026-09-21) - but the file descriptor it inherited
still reaches it. Where there is no `/proc` (macOS) it asks `ps` instead:
`ps -o tty= -p` is the one spelling BSD and procps share, `ttys001` is under
`/dev`, and `?`/`??` for none is not a character device, so a headless run
rings nowhere and says nothing.

A file, so what it says can be read and diffed, handed over as a string
([`agent_settings`](@ref)); beside the code and not in `data/`, because it
names nobody and changes with the program.
"""
const AGENT_SETTINGS = joinpath(ROOT, "cli", "claude-settings.json")

"""The items whose agent rang with nobody looking - `bell` on an agent
session, by the url it was tagged with.

What `Marks.rang` is made of: the third reason a row is unread, beside the
wake table and a snooze that ran out, and the second that GitHub did not do.
Read once per `refilter!` the way the records are, and once by `wl unread`;
a listing is one process. A session from before the url was tagged reads
back an empty one and is nobody's bell until it is entered again, which
re-tags it.
"""
rang_urls(rows = session_list()) =
    Set{String}(r.url for r in rows if r.kind == "agent" && r.bell && !isempty(r.url))

"""Silence the item's agent, as every mark that reads the item does.

The woken-snooze rule again: every mark stamps the last movement, and a bell
left standing beside the stamp would keep the row unread whatever was pressed.
So `e`, `s`, `x` and the shell's marks clear it, through `mux_seen!` - an
attach tmux counts as looking. Answers the sessions it silenced, which is what
`z` rings again.
"""
function agent_seen!(url::AbstractString, rows = session_list())
    names = String[r.name for r in rows if r.kind == "agent" && r.bell && r.url == url]
    for n in names
        mux_seen!(n)
    end
    names
end

"Ring again what `agent_seen!` silenced: the undo of a mark."
agent_ring!(names) = foreach(mux_ring!, names)

"""Open an agent on this item's worktree, and watch it work.

Nothing has to be set up first. What it should do is asked as it starts
(`AgentPromptView`) and handed over on its command line, and may be nothing.

The checkout is not described to it either. An agent already reads its working
directory and the branch there from its own system prompt, so anything added
here would be a second, staler copy of what it can see - and a system prompt
survives `/clear`, so a stale copy would outlive every correction made from
inside.
"""
function open_agent(it::Item, ctrl, say = _ -> nothing; items = Item[])
    enter_session(it, ctrl, :agent, (_, _) -> agent_cmd(), say; items)
end

"""Open a shell on this item's checkout, in its worktree's session, and show it.

Leaving the pane is not ending it: come back to the same checkout and the same
shell is still there, with whatever was half-typed still on the line.
"""
open_terminal(it::Item, ctrl, say = _ -> nothing; items = Item[]) =
    enter_session(it, ctrl, :shell, (_, _) -> get(ENV, "SHELL", "/bin/sh"), say; items)
