# The word lists the composers know spelling by (`browse/spelling.jl`), as the
# artifact `wordlists` in `cli/Artifacts.toml`: one directory, a list to a
# file, fetched by `Pkg.instantiate` with everything else. Made from the English
# Speller Database's lists at app.aspell.net, and made again the same way when
# the database moves on:
#
#     julia --project=cli cli/wordlists.jl wordlists-<date>
#
# which writes `wordlists-<date>.tar.gz` in the current directory and binds it
# in `Artifacts.toml` to that file under TermInput.jl's release of the same
# name - where it then has to be uploaded, or `Pkg.instantiate` fails on it.
# The date is the database's revision, which each list names at its head.
#
# Each list is the database's at its default size (60) and variant level,
# with accented spellings both with and without their accents. `<spelling>-hacker`
# is only the words its `special=hacker` list adds - the programmers' and the
# jargon file's: `grep`, `diff`, `idempotent`, `lexer`, `kludge` - so that it is
# a set of its own beside the plain list, and can be left out. The licence is
# at the head of each file, above the `---` that ends it, as it asks to be.

import Pkg, SHA, Downloads
using Pkg.Artifacts

const SPELLINGS = ("US" => "en_US", "GBs" => "en_GB")
const APP = "https://app.aspell.net/create?max_size=60&diacritic=both&download=wordlist&encoding=utf-8&format=inline"
const RELEASES = "https://github.com/vtjnash/TermInput.jl/releases/download"

"The text above the `---` line, and the words below it."
function split_list(text::AbstractString)
    lines = split(text, '\n')
    k = findfirst(==("---"), rstrip.(lines))
    k === nothing && error("no `---` line: not a list from app.aspell.net")
    (join(lines[1:(k - 1)], "\n"), filter!(!isempty, strip.(lines[(k + 1):end])))
end

fetchtext(url) = String(take!(Downloads.download(url, IOBuffer())))

function make_wordlists(tag::AbstractString)
    toml = joinpath(@__DIR__, "Artifacts.toml")
    h = create_artifact() do dir
        for (sp, name) in SPELLINGS
            plain = fetchtext(string(APP, "&spelling=", sp))
            hacker = fetchtext(string(APP, "&spelling=", sp, "&special=hacker"))
            write(joinpath(dir, name * ".txt"), plain)
            head, words = split_list(hacker)
            extra = setdiff(Set(words), Set(last(split_list(plain))))
            open(joinpath(dir, name * "-hacker.txt"), "w") do io
                println(io, head)
                println(io, "\nOnly the words of this list that the same list with no Special")
                println(io, "does not have.")
                println(io, "---")
                foreach(w -> println(io, w), sort!(collect(extra)))
            end
        end
    end
    file = abspath(string(tag, ".tar.gz"))
    sha = archive_artifact(h, file)
    bind_artifact!(toml, "wordlists", h; force = true,
                   download_info = [(string(RELEASES, "/", tag, "/", basename(file)), sha)])
    println("wordlists: ", file, "\n  tree ", bytes2hex(h.bytes), "\n  sha256 ", sha,
            "\n  upload it to ", RELEASES, "/", tag, "/")
end

abspath(PROGRAM_FILE) == (@__FILE__) && make_wordlists(only(ARGS))
