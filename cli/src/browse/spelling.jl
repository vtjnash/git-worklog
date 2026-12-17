# The words a composer knows, so that it can mark the ones it does not.
#
# TermInput marks and nothing else (`TermInput.misspelt`): a word of prose no
# set it is handed has is underlined where it is written, and which sets those
# are is this program's. Three kinds, each a set of its own:
#
#   * the word lists `[spelling] lists` names - a url, downloaded once by the
#     browser's launch into `cache/words/`, or a file on this machine, read
#     where it is (`/usr/share/dict/words`, a list of your own);
#   * `[spelling] words`, yours, written down in your config;
#   * the people the list knows - every author, you, and whoever the item
#     names - since a login is a word anybody writing to them spells.
#
# Nothing is marked until a list has been read: logins and your own words
# alone would mark every other word on the screen, and a first launch's
# download is not there yet when the first composer opens.

"""Every word list read so far, by the source `[spelling] lists` names it as.
Read once a process: a list is a hundred thousand words, and a composer is
opened far more often than a list changes."""
const WORDLISTS = Dict{String,Set{String}}()

isurl(src::AbstractString) = occursin(r"^https?://", src)

"Where a downloaded list is kept: in the cache, which is safe to lose, by its url."
wordsfile(src::AbstractString) =
    joinpath(cachedir(), "words", bytes2hex(sha256(src))[1:32] * ".txt")

"Where the list `src` names is read from."
wordspath(src::AbstractString) = isurl(src) ? wordsfile(src) : expanduser(src)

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

"""The list `src` names, or `nothing` while there is none to read: a url not
downloaded yet, a file that is not there."""
function wordlist(src::String)
    s = get(WORDLISTS, src, nothing)
    s === nothing || return s
    f = wordspath(src)
    isfile(f) || return nothing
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
has been read, `[spelling] words`, and `people`'s logins - or nothing at all
while no list has been, which marks nothing.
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
the background - the browser's launch asks, and the composers opened after one
lands are marked. How many it started. A list that fails is logged and asked
again at the next launch; to take a newer copy of one, delete its file under
`cache/words/`.

At the launch and not when a composer opens: a key press does not wait on the
network, and the suite and the precompile workload open composers with no
network to ask.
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
