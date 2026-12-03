# Terminal Launcher's fish setup. Your own fish_prompt or fish_greeting
# (fish_config, or ~/.config/fish/functions/) takes over from these.

# Claude Code and agy install into ~/.local/bin.
# (fish_add_path skips a folder that doesn't exist yet, before the first install.)
contains -- $HOME/.local/bin $PATH; or set -gx PATH $HOME/.local/bin $PATH

# Tell the launcher the current folder, so a tab restored after a restart
# opens where it was.
function __tl_report_cwd --on-variable PWD
    printf '\e]7777;cwd;%s\a' $PWD
end
status is-interactive; and __tl_report_cwd

# Unknown commands: one line, and the install command when pacman has it.
function fish_command_not_found
    set -l cmd $argv[1]
    if pacman -Si -- $cmd >/dev/null 2>&1
        printf 'fish: %s is not installed. Install it with: pacman -Syu %s\n' $cmd $cmd >&2
    else
        printf 'fish: unknown command: %s\n' $cmd >&2
    end
end

# A short prompt like the launcher's own: folder, git branch, $.
if not test -e $__fish_config_dir/functions/fish_prompt.fish
    function fish_prompt
        set -l last $status
        set_color $fish_color_cwd
        echo -n (prompt_pwd)
        set_color normal
        fish_vcs_prompt
        if test $last -ne 0
            set_color $fish_color_status
            echo -n " [$last]"
            set_color normal
        end
        echo -n ' $ '
    end
end

# System info on start, like a Linux login. Each row prints only when its
# value could be read (Android hides some of /proc).
function __tl_row
    test -n "$argv[2]"; or return
    set_color $fish_color_cwd
    printf '%-7s ' $argv[1]
    set_color normal
    echo $argv[2]
end

if not test -e $__fish_config_dir/functions/fish_greeting.fish
    function fish_greeting
        if set -q fish_greeting
            test -n "$fish_greeting"; and echo $fish_greeting
            return
        end
        set -l distro Linux
        test -r /etc/os-release; and set distro (string match -rg '^PRETTY_NAME="?([^"]*)"?' < /etc/os-release)
        __tl_row os "$distro "(uname -m)
        # Written by the launcher (Android's own programs can't run in here).
        set -l phone
        test -r /etc/terminal-launcher/device; and read -l phone < /etc/terminal-launcher/device
        __tl_row phone "$phone"
        __tl_row kernel (uname -sr)
        if test -r /proc/uptime
            set -l s (string split -f1 '.' -- (string split -f1 ' ' -- (cat /proc/uptime 2>/dev/null)) 2>/dev/null)
            if string match -qr '^\d+$' -- "$s"
                set -l d (math -s0 "$s / 86400")
                set -l up (printf '%d:%02d' (math -s0 "$s % 86400 / 3600") (math -s0 "$s % 3600 / 60"))
                test $d -gt 0; and set up "$d days, $up"
                __tl_row uptime $up
            end
        end
        if test -r /proc/meminfo
            set -l total (string match -rg '^MemTotal:\s+(\d+)' < /proc/meminfo)
            set -l avail (string match -rg '^MemAvailable:\s+(\d+)' < /proc/meminfo)
            if test -n "$total" -a -n "$avail"
                __tl_row memory (printf '%.1f / %.1f GiB' (math "($total - $avail) / 1048576") (math "$total / 1048576"))
            end
        end
        set -l df (df -Pk / 2>/dev/null | tail -n 1 | string split -n ' ')
        if test (count $df) -ge 4; and string match -qr '^\d+$' -- $df[2] $df[3]
            __tl_row disk (printf '%.0f / %.0f GiB' (math "$df[3] / 1048576") (math "$df[2] / 1048576"))
        end
        set -l shell "fish $version"
        command -q pacman; and set shell "$shell · "(count (pacman -Qq 2>/dev/null))" packages"
        __tl_row shell $shell
        __tl_row tips "phone help · files: /sdcard"
    end
end
