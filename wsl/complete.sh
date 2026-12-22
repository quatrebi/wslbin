# wslbin completion helper. It runs inside WSL: "wslbin --complete" passes this text to
#   bash --noprofile --norc -c "<this text>" complete <cword> <word0> <word1> ...
# and reads the candidates for words[cword] from the output, one per line. The exit status is 0.
#
# The candidates come from bash-completion, the code that bash itself runs when you press Tab,
# so they are the same as in a Linux terminal. wslbin has already turned Windows paths into
# Linux paths and turns the candidates back.

cword=$1
shift
words=("$@")
cmd=${words[0]}

if [ -r /usr/share/bash-completion/bash_completion ]; then
    . /usr/share/bash-completion/bash_completion >/dev/null 2>&1
fi

# The words arrive from the shell already split at blanks and without their quoting: they are literal
# text. In a terminal a completion function gets the text as it was typed, with its quoting, and many
# evaluate it (the ones of docker, kubectl and gh do). So the text is quoted again, and nothing in it
# may run:
#  1. a word is split at @ = : only; > < ; | & ( are always quoted here, so readline would not split;
#  2. the characters that the shell acts on get a backslash, in the current word also the blank. In an
#     earlier word the blank stays as it is only when the word is a file or folder that exists:
#     git -C "sub dir" and make -C "sub dir" use the word as it stands. Any other word gets the
#     backslash, or a function that does eval x=$word would run what follows the blank;
#  3. in the earlier words $ ` " ' and a newline become _: a backslash does not hold when a word is put
#     in quotes or evaluated a second time, and an earlier word is only context;
#  4. a current word that holds one of those five is not given to the completion function at all: only
#     file names are offered for it.
#
# Readline splits a word at these characters, and completion functions expect each separator to be a
# word of its own: "--file=x" is "--file", "=", "x".
breaks='@=:'

split_word() {
    pieces=()
    local s=$1 piece='' sep='' c i
    for ((i = 0; i < ${#s}; i++)); do
        c=${s:i:1}
        if [[ $breaks == *"$c"* ]]; then
            if [[ -n $piece ]]; then pieces+=("$piece"); piece=''; fi
            sep+=$c
        else
            if [[ -n $sep ]]; then pieces+=("$sep"); sep=''; fi
            piece+=$c
        fi
    done
    if [[ -n $piece ]]; then pieces+=("$piece"); fi
    if [[ -n $sep ]]; then pieces+=("$sep"); fi
}

# Sets REPLY to $1 with a backslash in front of each of the characters of $2.
special=$'\t\\;&|<>()*?[]{}#'
quote_piece() {
    local s=$1 out='' c i
    for ((i = 0; i < ${#s}; i++)); do
        c=${s:i:1}
        [[ $2 == *"$c"* ]] && out+=\\
        out+=$c
    done
    REPLY=$out
}
# (a bracket expression of a pattern: used without quotes)
unsafe=$'[$`"\'\n]'

COMP_WORDS=()
new_cword=0
cur=''
raw_cur=''
raw_word=''
prefix=''
line=''
for i in "${!words[@]}"; do
    w=${words[i]}
    (( i == cword )) || w=${w//$unsafe/_}
    split_word "$w"
    if (( i == cword )); then
        # the word being completed ends with the piece after the last separator (possibly empty)
        if [[ -z $w || $breaks == *"${w: -1}"* ]]; then pieces+=(''); fi
        raw_cur=${pieces[${#pieces[@]} - 1]}
        prefix=${w%"$raw_cur"}
        raw_word=$w
    elif (( ! ${#pieces[@]} )); then
        pieces=('')
    fi
    line+=' '
    for piece in "${pieces[@]}"; do
        typed=${piece/#'~/'/"$HOME/"}
        if (( i != cword )) && [[ -e $typed ]]; then quote_piece "$piece" "$special"; else quote_piece "$piece" "$special "; fi
        COMP_WORDS+=("$REPLY")
        line+=$REPLY
    done
    if (( i == cword )); then
        new_cword=$(( ${#COMP_WORDS[@]} - 1 ))
        cur=$REPLY
    fi
done
prev=''
if (( new_cword > 0 )); then prev=${COMP_WORDS[new_cword - 1]}; fi

COMP_CWORD=$new_cword
COMP_LINE=${line:1}
COMP_POINT=${#COMP_LINE}
COMP_TYPE=9
COMP_KEY=9
COMPREPLY=()

# Removes shell quoting: backslash + character -> character. Sets REPLY.
unquote() {
    local s=$1 out=''
    while [[ -n $s ]]; do
        if [[ $s == \\?* ]]; then
            out+=${s:1:1}
            s=${s:2}
        else
            out+=${s:0:1}
            s=${s:1}
        fi
    done
    REPLY=$out
}

# In a real completion readline removes the quoting from the word before compgen looks for
# files. In a plain "bash -c" nothing does, and a name with a space is then not found. The word that
# a function hands over is quoted once (the current word, as made above) or twice (bash-completion's
# _filedir quotes it again: "./sub\\\ dir/"): 0, 1 or 2 levels are removed, as many as it takes to
# get back to text that was typed. A word that was not typed loses one level.
compgen() {
    local n=$# args=("$@")
    if (( n >= 2 )) && [[ ${args[n - 2]} == -- ]]; then
        local typed=${raw_word/#'~'/$HOME} level REPLY
        REPLY=${args[n - 1]}
        for level in 1 2; do
            [[ $raw_word == *"$REPLY" || $typed == *"$REPLY" ]] && break
            unquote "$REPLY"
        done
        if [[ $raw_word != *"$REPLY" && $typed != *"$REPLY" ]]; then unquote "${args[n - 1]}"; fi
        args[n - 1]=$REPLY
    fi
    builtin compgen "${args[@]}"
}

# Functions ask for these through compopt, which only works inside real completion.
opt_filenames=0
opt_fallback=0
compopt() {
    local a
    for a in "$@"; do
        case $a in
            filenames) opt_filenames=1 ;;
            default | bashdefault) opt_fallback=1 ;;
        esac
    done
    return 0
}

# What bash does on the first Tab for a command that has no completion yet: load completions/<cmd>
# and register it. Some commands are registered by bash_completion itself (ls, grep, cat and sort
# use _longopt), and the loader would replace those with the minimal completion: so it is only
# asked for the others.
spec=$(complete -p "$cmd" 2>/dev/null)
if [[ -z $spec ]]; then
    _completion_loader "$cmd" >/dev/null 2>&1
    spec=$(complete -p "$cmd" 2>/dev/null)
fi

if [[ $spec == *' -o '* ]]; then
    [[ $spec == *'-o filenames'* ]] && opt_filenames=1
    [[ $spec == *'-o default'* || $spec == *'-o bashdefault'* ]] && opt_fallback=1
fi

if [[ $raw_word == *$unsafe* ]]; then
    # rule 4 above (the whole word: the piece before an = or : reaches a function as well). The names
    # are found by a pattern in which what was typed is literal text, not by "compgen -f": bash 5.3
    # runs the command in $((a[$(command)]))/f while it looks for the files. For the same reason
    # "-o default" must not fall back to compgen here.
    opt_filenames=1
    opt_fallback=0
    start=$raw_cur
    if [[ $start == '~/'* ]]; then start=$HOME${start:1}; fi
    shopt -s nullglob dotglob
    for f in "$start"*; do
        if [[ $raw_cur == '~/'* ]]; then f='~'${f#"$HOME"}; fi
        COMPREPLY+=("$f")
    done
    shopt -u nullglob dotglob
elif [[ $spec =~ ' -F '([^ ]+) ]]; then
    fn=${BASH_REMATCH[1]}
    # $1 is quoted as the words are: _parse_help "$1" evaluates it
    { "$fn" "${COMP_WORDS[0]}" "$cur" "$prev"; } >/dev/null 2>&1
elif [[ -n $spec ]]; then
    # complete -W "..." / -f / -d / -A action ... cmd: the same options go to compgen
    opts=${spec#complete }
    opts=${opts% "$cmd"}
    mapfile -t COMPREPLY < <(eval "compgen $opts -- \"\$cur\"" 2>/dev/null)
else
    opt_filenames=1
    mapfile -t COMPREPLY < <(compgen -f -- "$cur" 2>/dev/null)
fi

if (( ${#COMPREPLY[@]} == 0 && opt_fallback )); then
    opt_filenames=1
    mapfile -t COMPREPLY < <(compgen -f -- "$cur" 2>/dev/null)
fi

# Functions that do not use "-o filenames" quote the candidates themselves (rsync gives
# "Program\ Files"), because readline inserts them as they are. The shells that call wslbin do
# their own quoting, so the backslashes go.
declare -A seen
for c in "${COMPREPLY[@]}"; do
    if (( ! opt_filenames )); then
        # a space after the word means "this word is finished" to readline; the callers add their own
        [[ $c == *' ' && $c != *'\ ' ]] && c=${c% }
        unquote "$c"
        c=$REPLY
    fi
    [[ -z $c || -n ${seen[$c]+x} ]] && continue
    seen[$c]=1
    # readline puts a slash after a directory when the completion is for file names; a leading
    # ~ has to be expanded before the test can see the directory
    d=$c
    if [[ $d == '~' || $d == '~/'* ]]; then d=$HOME${d:1}; fi
    if (( opt_filenames )) && [[ -d $d && $c != */ ]]; then c+=/; fi
    # the function completed only the last piece; the caller replaces the whole word
    if [[ -n $prefix && $c != "$prefix"* ]]; then c=$prefix$c; fi
    printf '%s\n' "$c"
done
exit 0
