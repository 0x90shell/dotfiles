#!/usr/bin/env bash
# Flag AI-slop register in documents Claude creates.
#
# Three ways in:
#   PostToolUse Write|Edit   checks the file just written.
#   PostToolUse Bash         checks documents under the session cwd that changed
#                            since the last Bash check (docx built with zip, PDFs
#                            from soffice, heredoc-written markdown).
#   CLI: check-slop.sh FILE...   checks the named files (used by the
#                            simplified-english skill for its before/after count).
#
# Wired with asyncRewake so it never blocks the call. Exit 2 wakes the model with
# the findings; exit 0 is silent.
#
# Documents only: md, markdown, txt, html, htm, docx, pptx, pdf. Code comments and
# identifiers are out of scope: a variable named "robust_parse" is not slop, and
# false positives there would be constant.
set -uo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"

DOC_EXT_RE='\.(md|markdown|txt|html?|docx|pptx|pdf)$'

# Print the readable text of a document, or nothing if it cannot be read.
extract() {
    local f=$1
    case ${f,,} in
        *.md | *.markdown | *.txt) cat -- "$f" ;;
        *.html | *.htm) sed -e 's/<[^>]*>/ /g' -- "$f" ;;
        *.docx) unzip -p -- "$f" 'word/document.xml' 'word/header*.xml' 'word/footer*.xml' 2>/dev/null |
            sed -e 's/<\/w:p>/\n/g' -e 's/<[^>]*>//g' ;;
        *.pptx) unzip -p -- "$f" 'ppt/slides/slide*.xml' 'ppt/notesSlides/*.xml' 2>/dev/null |
            sed -e 's/<\/a:p>/\n/g' -e 's/<[^>]*>//g' ;;
        *.pdf) pdftotext -q -- "$f" - 2>/dev/null ;;
    esac
}

# True if a .slop-ignore file sits in the file's directory or any parent. Use it for
# folders of quoted third-party text (job postings, source documents), which must not
# be rewritten and should not carry a marker line inside them.
ignored_dir() {
    local d
    d=$(dirname -- "$(realpath -- "$1")")
    while [[ $d != / ]]; do
        [[ -e $d/.slop-ignore ]] && return 0
        d=$(dirname -- "$d")
    done
    return 1
}

# True if git ignores the file (.gitignore or .git/info/exclude). Ignored files never
# reach a remote, so their register does not matter: local AI notes, generated caches.
# Tracked files and files outside any repo are still checked (check-ignore exits 1/128).
git_ignored() {
    local abs
    abs=$(realpath -- "$1") || return 1
    git -C "$(dirname -- "$abs")" check-ignore -q -- "$abs" 2>/dev/null
}

# Print findings for one file. Prints nothing when the file is clean.
check_file() {
    local f=$1 text n report=""
    ignored_dir "$f" && return 0
    git_ignored "$f" && return 0
    # unzip exits 11 when an optional member (header, notes) is absent; under
    # pipefail that fails the pipeline even though the text came through.
    text=$(extract "$f" || true)
    [[ -n $text ]] || return 0

    # A file that DEFINES this vocabulary has to contain it. Style guides, skills and
    # the banned-word list itself opt out with a marker line.
    grep -q 'slop-check: ignore' <<<"$text" && return 0

    # Em dashes. CLAUDE.md forbids these outright, and ASD-STE100 agrees.
    # grep -c counts matching LINES; count occurrences instead.
    n=$(grep -o '—' <<<"$text" | wc -l)
    [[ $n -gt 0 ]] && report+="  $n em dash(es). Rewrite as two sentences, or use a colon."$'\n'

    # Register words that mark generated prose.
    local w c
    for w in delve robust leverage seamless comprehensive crucial pivotal landscape realm \
        testament underscore myriad intricate nuanced; do
        c=$(grep -oi "\\b${w}[a-z]*\\b" <<<"$text" | wc -l)
        [[ $c -gt 0 ]] && report+="  \"$w\" x$c"$'\n'
    done

    # "It's not X, it's Y" and its variants.
    if grep -qiE "(it'?s|it is|this is|that'?s) not (just |merely |only )?[a-z' -]{2,40}, (it'?s|it is|but|rather) " <<<"$text"; then
        report+="  negation-parallelism construction (\"it's not X, it's Y\"). State the thing directly."$'\n'
    fi

    # Opener and closer pleasantries.
    grep -qiE '^\s*(great|excellent|perfect) (question|point)' <<<"$text" && report+="  opener pleasantry"$'\n'
    grep -qiE '(hope this helps|let me know if|feel free to)' <<<"$text" && report+="  closer pleasantry"$'\n'

    [[ -n $report ]] && printf 'Slop check on %s:\n%s' "$f" "$report"
    return 0
}

files=()
if [[ $# -gt 0 ]]; then
    files=("$@")
else
    payload=$(cat)
    tool=$(jq -r '.tool_name // ""' <<<"$payload")
    if [[ $tool == Bash ]]; then
        # Documents under cwd changed since the previous Bash check in this session.
        cwd=$(jq -r '.cwd // ""' <<<"$payload")
        sid=$(jq -r '.session_id // "nosession"' <<<"$payload")
        [[ -n $cwd && -d $cwd ]] || exit 0
        stamp="/tmp/claude-slop-stamp-$(id -u)-${sid//[^A-Za-z0-9_-]/}"
        if [[ -f $stamp ]]; then
            while IFS= read -r -d '' f; do
                files+=("$f")
            done < <(find "$cwd" -maxdepth 4 \( -name .git -o -name node_modules -o -name unpacked \) -prune \
                -o -type f -newer "$stamp" -regextype posix-extended -iregex ".*${DOC_EXT_RE}" -print0 2>/dev/null)
        fi
        touch "$stamp"
    else
        f=$(jq -r '.tool_response.filePath // .tool_input.file_path // ""' <<<"$payload")
        [[ -n $f ]] && files=("$f")
    fi
fi

out=""
for f in "${files[@]}"; do
    [[ -f $f ]] || continue
    grep -qiE "$DOC_EXT_RE" <<<"$f" || continue
    out+=$(check_file "$f")
    [[ -n $out && ${out: -1} != $'\n' ]] && out+=$'\n'
done

[[ -n $out ]] || exit 0
{
    printf '%s' "$out"
    printf 'CLAUDE.md bans this register. Fix it in the file, do not just acknowledge it.\n'
} >&2
exit 2
