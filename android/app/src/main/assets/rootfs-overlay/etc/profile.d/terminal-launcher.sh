# Terminal Launcher: links open on the phone.
export BROWSER=xdg-open
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac
