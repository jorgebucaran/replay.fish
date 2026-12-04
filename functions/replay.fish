function replay --description "Run Bash commands replaying changes in Fish"
    # default value
    set --local output source
    argparse -sn replay h/help v/version o/output -- $argv || exit

    if set -q _flag_output
        set output cat
    end
    if set -q _flag_version
        echo "replay, version 1.3.0"
        return
    end
    if set -q _flag_help
        echo "Usage: replay <commands>  Run Bash commands replaying changes in Fish"
        echo "Options:"
        echo "       -o or --output   Write the changes to stdout instead of applying them"
        echo "       -v or --version  Print version"
        echo "       -h or --help     Print this help message"
        return
    end

    set -l fifodir "$(mktemp -d --suffix=fish-replay-fifos)" || return
    set -l cmdout
    if command test -p /dev/stdout
        set cmdout "$fifodir/stdout"
        mkfifo "$cmdout"
        cat "$cmdout" &
        # dbg echo "REROUTING STDOUT to $cmdout"
    else
        # dbg echo "REROUTING STDOUT to /dev/tty"
        set cmdout '/dev/tty'
    end
    set -l cmdouterr
    if command test -p /dev/stderr
        set cmdouterr "$fifodir/stderr"
        mkfifo "$cmdouterr"
        cat "$cmdouterr" >&2 &
        # dbg echo "REROUTING STDERR to $cmdouterr"
    else
        # dbg echo "REROUTING STDERR to /dev/tty"
        set cmdouterr '/dev/tty'
    end
    set -l cmdin
    if command test -p /dev/stdin
        set cmdin "$fifodir/stdin"
        mkfifo "$cmdin"
        tee -a "$cmdin" >/dev/null &
        # dbg echo "REROUTING STDIN from $cmdin"
    else
        set cmdin '/dev/tty'
        # dbg echo "REROUTING STDIN from /dev/tty"
    end
    # List of env variables we've seen
    set -l env
    # Separator between variable names and values (like an equal sign)
    set -l argv $argv[1] (string escape -- $argv[2..-1])
    # capture the result of the command
    set -l lines (command bash -c "
        eval \"\$@\" <$cmdin 2>$cmdouterr >$cmdout
        status=\$?
        # Exit if it failed
        [ \"\$status\" != 0 ] && exit \$status

        # get all variables
        printf '%s\\0' ENV
        printenv -0

        # get all aliases
        printf '%s\\0' ALIAS
        alias
        printf '\\0'

        # get all variables
        printf '%s\\0' FUNCTION
        declare -F | while read -r f; do
                # Write some separating text
                printf '%s\\0' fndecl \"\${f##* }\"
                # Get the function body
                \$f
                printf '\\0'
            done
        printf '\\0'
    " -- $argv[1..-1] | string split0) || return 1


    rm -r "$fifodir"

    set -l i 1
    set -l linecount (count $lines)
    while test $linecount -gt $i
        set -l resource "$lines[$i]"
        set i (math $i + 1)
        switch "$resource"
        case ENV
            while string match -rq '^[A-Za-z_][A-Za-z_0-9]*=' "$lines[$i]"
                # Split the variable into its name and value
                set line (string split -m 1 -- = "$lines[$i]")
                set -l name $line[1]
                set -l value $line[2]

                # Mark variable as seen
                set -a env "$name"

                # ignore certain variables
                if not contains -- "$name" _ OLDPWD SHLVL PS1 BASH_FUNC
                    # set the variable, handling special variable names
                    switch "$name"
                    case PATH
                        echo set PATH (string split -- : "$value" | string escape)
                    case PWD
                        echo builtin cd "\"$value\""
                    case \*
                        echo set --global --export "$name" "$(string escape -- "$value")"
                    end
                end

                set i (math $i + 1)
            end
            for name in (set --export --names)
                contains -- $name $env || echo "set --erase $name"
            end
        case ALIAS
            set -l j 1
            set -l aliases (string split -- \n "$lines[$i]")
            # set aliases_joined "$(string join '; ' $aliases)" # for bash aliases
            # echo "ALIASES JOINED: $aliases_joined" >&2
            while string match -rq '^alias ' $aliases[$j]
                set -l line (string replace -rm1 '^alias ' '' "$aliases[$j]")

                # Split the variable into its name and value
                set line (string split -m 1 -- = "$line")
                set -l name  "$line[1]"
                set -l value "$line[2]"
                # set script "$(echo -- "$aliases_joined shopt -s expand_aliases; eval \"$name \$@\"" | string escape)" # for bash aliases

                # echo alias "$name" "$(echo -- REPLAY_ONLY_ENV=true replay bash -c "$script" -- | string escape)" # for bash aliases
                echo alias "$name" "$value"
                set j (math $j + 1)
            end
            set i (math $i + 1)
        case FUNCTION
            while test "$lines[$i]" = 'fndecl'
                set i (math $i + 1)

                # Extract function name and body
                set name "$lines[$i]"
                set i (math $i + 1)
                set body "$lines[$i]"
                set i (math $i + 1)

                # Filter out functions prefixed with an underscore
                if not string match -rq '^_.*' -- "$name" && not type "$name" &>/dev/null
                    # Make a function
                    printf '%s\n'                                                             \
                        "function $name"                                                      \
                        "    set -l body $(string escape "$body")"                            \
                        "    set -l name $(string escape "$name")"                            \
                        "    replay \"\$body\" \"\$name\" \$argv" \
                        "end"
                end
            end
        case \*
            echo "replay: error: unhandled resource type: '$resource'" >&2
            return
            set i (math $i + 1)
        end
    end | $output
end
