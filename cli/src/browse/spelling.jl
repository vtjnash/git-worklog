# The words a composer knows, so that it can mark the ones it does not.
#
# TermInput marks and nothing else (`TermInput.misspelt`): a word of prose no
# set it is handed has is underlined where it is written, and which sets those
# are is this program's. Three kinds, each a set of its own:
#
#   * the word lists `[spelling] lists` names - a list of the `wordlists`
#     artifact by name, which `Pkg.instantiate` fetched with everything else
#     (`cli/wordlists.jl` makes it) and every project on the machine shares;
#     a url of your own, downloaded once by the browser's launch into
#     `cache/words/`; or a file on this machine by its path;
#   * `[spelling] words`, yours, written down in your config;
#   * the people the list knows - every author, you, and whoever the item
#     names - since a login is a word anybody writing to them spells.
#
# Nothing is marked until a list has been read: logins and your own words
# alone would mark every other word on the screen.

"""Every word list read so far, by the name `[spelling] lists` gives it.
Read once a process: a list is a hundred thousand words, and a composer is
opened far more often than a list changes."""
const WORDLISTS = Dict{String,Set{String}}()

"""The `wordlists` artifact's directory, or `nothing` where it is not
installed - a checkout `Pkg.instantiate` has not been run in since it was
added. Asked of the files and not of Pkg, which `wl` does not load."""
function wordlists_dir()
    h = Artifacts.artifact_hash("wordlists", joinpath(ROOT, "cli", "Artifacts.toml"))
    h === nothing && return nothing
    Artifacts.artifact_exists(h) ? Artifacts.artifact_path(h) : nothing
end

isurl(src::AbstractString) = occursin(r"^https?://", src)

"Where a list downloaded from a url is kept: in the cache, which is safe to lose, by its url."
wordsfile(src::AbstractString) =
    joinpath(cachedir(), "words", bytes2hex(sha256(src))[1:32] * ".txt")

"""Where the list `src` is read from: a url's download, a path when it looks
like one, and otherwise the artifact's list of that name - `en_US`,
`en_US-hacker` - or `nothing` when there is no artifact to look in."""
function wordspath(src::AbstractString)
    isurl(src) && return wordsfile(src)
    (occursin('/', src) || occursin('\\', src) || startswith(src, '~')) && return expanduser(src)
    d = wordlists_dir()
    d === nothing ? nothing : joinpath(d, string(src, ".txt"))
end

"""
    read_words(text) -> Set{String}

A word list, one word to a line. The lists app.aspell.net makes have their
licence on top, ended by a line `---`; what is above one is not words. A
hunspell `.dic`'s affix flags after a `/` are dropped, and with them every form
they would have made - a list to read from is a list of whole words.
"""
function read_words(text::AbstractString)
    out = Set{String}()
    lines = split(text, '\n')
    k = findfirst(l -> rstrip(l) == "---", lines)
    for l in (k === nothing ? lines : @view lines[(k + 1):end])
        w = strip(first(split(l, '/')))
        isempty(w) || push!(out, String(w))
    end
    out
end

"""The list `src` names, or `nothing` while there is none to read: an
artifact not installed, a url not downloaded yet, a file that is not there."""
function wordlist(src::String)
    s = get(WORDLISTS, src, nothing)
    s === nothing || return s
    f = wordspath(src)
    (f === nothing || !isfile(f)) && return nothing
    s = try
        read_words(read(f, String))
    catch e
        logerror!(e, catch_backtrace(), string("word list ", src))
        return nothing
    end
    WORDLISTS[src] = s
end

"""
    spelling_words(people) -> Vector{Set{String}}

What a composer is handed as `words`: each list `[spelling] lists` names that
could be read, `[spelling] words`, and `people`'s logins - or nothing at all
when no list could be, which marks nothing.
"""
function spelling_words(people)
    sp = jdict(config(), :spelling)
    sets = Set{String}[]
    for src in jstrs(sp, :lists)
        s = wordlist(src)
        s === nothing || push!(sets, s)
    end
    isempty(sets) && return sets
    own = jstrs(sp, :words)
    isempty(own) || push!(sets, Set(own))
    # Lower case: GitHub compares logins without it, and a word is asked
    # in lower case when it is not known as written.
    push!(sets, Set{String}(lowercase(String(p)) for p in people if !isempty(p)))
    sets
end

"The words a composer about `it` knows: `spelling_words` with the people the list knows."
spelling_words(st::BState, it::Item) =
    spelling_words(people(st, it.assignees, [it.author]))

"""
    fetch_wordlists!() -> Int

Download each list `[spelling] lists` names by url that is not on disk yet, in
the background - the browser's launch asks, and a composer opened after one
lands marks by it. How many it started. One that fails is logged and asked
again at the next launch; for a newer copy of one, delete its file under
`cache/words/`.

Only a url: the artifact's lists were fetched by `Pkg.instantiate`, with the
rest of what the program needs. And at the launch, never when a composer
opens: a key press does not wait on the network, and the suite and the
precompile workload open composers with none to ask.
"""
function fetch_wordlists!()
    n = 0
    for src in jstrs(jdict(config(), :spelling), :lists)
        (isurl(src) && !isfile(wordsfile(src))) || continue
        fetching(string("words:", src)) do
            download_words(src)
        end
        n += 1
    end
    n
end

"One list, fetched and written where `wordlist` reads it, whole or not at all."
function download_words(src::String)
    r = HTTP.request("GET", src, ["User-Agent" => "worklog"];
                     status_exception = false, retry = false, cookies = false)
    r.status == 200 || error("word list: HTTP ", r.status, " from ", src)
    text = String(r.body)
    isempty(read_words(text)) && error("word list: no words in ", src)
    f = wordsfile(src)
    mkpath(dirname(f))
    write_atomic(f, text)
    nothing
end
