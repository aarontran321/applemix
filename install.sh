#!/bin/sh
#
# Installs the latest OrchardMixer release, or replaces the copy already there.
#
#   curl -fsSL https://raw.githubusercontent.com/aarontran321/orchardmixer/main/install.sh | sh
#
# OrchardMixer is not notarized. curl does not quarantine what it downloads, so the
# app opens without the Gatekeeper prompt a browser download gets, and there is
# no quarantine flag to remove. In place of that check, this refuses anything
# whose signature doesn't verify or that isn't OrchardMixer.
#
# ORCHARDMIXER_DIR installs somewhere other than /Applications.

set -eu

die() { echo "OrchardMixer: $*" >&2; exit 1; }

# In a function called on the last line, so a partial download runs nothing.
main() {
    url="https://github.com/aarontran321/orchardmixer/releases/latest/download/OrchardMixer.zip"
    bundle_id="dev.applemix.AppleMix"
    dir="${ORCHARDMIXER_DIR:-/Applications}"
    app="$dir/OrchardMixer.app"

    [ "$(uname -s)" = Darwin ] || die "this is a Mac app"
    os="$(sw_vers -productVersion)"
    major="$(echo "$os" | cut -d. -f1)"
    minor="$(echo "$os" | cut -d. -f2)"
    [ "$major" -gt 14 ] || { [ "$major" -eq 14 ] && [ "${minor:-0}" -ge 4 ]; } \
        || die "needs macOS 14.4 or later (this Mac has $os)"

    # Beside the destination, so putting the app in place is a rename.
    work="$(mktemp -d "$dir/.orchardmixer-install.XXXXXX" 2>/dev/null)" \
        || die "can't write to $dir; use an administrator account"
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM

    echo "Downloading OrchardMixer..."
    curl -fsSL "$url" -o "$work/OrchardMixer.zip" || die "the download failed"
    ditto -x -k "$work/OrchardMixer.zip" "$work/new" || die "couldn't unpack the download"

    # Releases may be signed ad hoc, which has no team to pin, so this checks
    # only that the signature is intact and the bundle is OrchardMixer. Once
    # releases are Developer ID signed, tighten it with
    #   -R '=identifier "dev.applemix.AppleMix" and anchor apple generic
    #       and certificate leaf[subject.OU] = "<TEAM_ID>"'
    codesign --verify --deep --strict "$work/new/OrchardMixer.app" 2>/dev/null \
        || die "the download's signature doesn't verify; nothing was installed"
    signed_id="$(codesign -dv "$work/new/OrchardMixer.app" 2>&1 | sed -n 's/^Identifier=//p')"
    [ "$signed_id" = "$bundle_id" ] \
        || die "the download isn't OrchardMixer (identifier '$signed_id'); nothing was installed"

    # Only once the new copy has checked out. Any running copy, wherever it is:
    # OrchardMixer runs one instance, so another copy would make the new one exit.
    # Quitting it also restores every app's normal output.
    # The app was called AppleMix up to 0.1.2.
    if pkill -x 'OrchardMixer|AppleMix'; then
        tries=0
        while pgrep -x 'OrchardMixer|AppleMix' >/dev/null; do
            tries=$((tries + 1))
            [ "$tries" -le 50 ] || die "quit OrchardMixer and run this again"
            sleep 0.1
        done
    fi

    if [ -e "$app" ]; then
        mv "$app" "$work/old.app" || die "couldn't replace $app"
    fi
    if ! mv "$work/new/OrchardMixer.app" "$app"; then
        [ ! -e "$work/old.app" ] || mv "$work/old.app" "$app"
        die "couldn't install to $dir"
    fi

    # Remove the copy under the old name, so there aren't two of the same app.
    old="$dir/AppleMix.app"
    if [ "$(defaults read "$old/Contents/Info" CFBundleIdentifier 2>/dev/null)" = "$bundle_id" ]; then
        rm -rf "$old" || echo "Couldn't remove $old; you can delete it." >&2
    fi

    open "$app" || die "installed to $app, but it didn't open"
    echo "OrchardMixer is installed and open: click the speaker icon in the menu bar."
    echo "The first time you lower an app, allow System Audio Recording when macOS asks;"
    echo "OrchardMixer relaunches once. Details: https://github.com/aarontran321/orchardmixer#get-started"
}

main "$@"
