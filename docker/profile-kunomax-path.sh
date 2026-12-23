# shellcheck shell=sh
# Installed as /etc/profile.d/kunomax.sh. Debian's /etc/profile resets PATH for
# every login shell (`bash -l`, `docker exec <c> bash -l`, ssh, the terminal
# tool's background `bash -lic`), dropping the image's ENV PATH dirs, so bare
# `kunomax` exits 127 there. Put them back in the ENV PATH order; dirs a login
# PATH already lists keep their position.
__kunomax_dirs="/opt/kunomax/.venv/bin /opt/kunomax/bin"
# The kunomax user's ~/.local/bin (profile wrappers, pip --user, uv tool) lives on
# the kunomax-writable data volume: only non-root shells get it, after the venv bin.
[ "$(/usr/bin/id -u)" = 0 ] || __kunomax_dirs="/opt/data/.local/bin $__kunomax_dirs"
for __kunomax_p in $__kunomax_dirs; do
    case ":$PATH:" in
        *":$__kunomax_p:"*) ;;
        *) PATH="$__kunomax_p:$PATH" ;;
    esac
done
unset __kunomax_p __kunomax_dirs
export PATH
