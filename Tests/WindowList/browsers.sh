fetch() {
    local at="$work/get-$1" name url
    case $1 in
        chrome) name="Google Chrome" url="https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg" ;;
        edge) name="Microsoft Edge" url="https://go.microsoft.com/fwlink/?linkid=2093504" ;;
        brave) name="Brave Browser" url="https://laptop-updates.brave.com/latest/osx/release" ;;
        vivaldi) name="Vivaldi" url="https://downloads.vivaldi.com/stable/Vivaldi.8.3.4191.64.universal.dmg" ;;
        opera) name="Opera" url="https://get.geo.opera.com/pub/opera/desktop/142.0.6098.63/mac/Opera_142.0.6098.63_Setup.dmg" ;;
        firefox) name="Firefox" url="https://download.mozilla.org/?product=firefox-latest-ssl&os=osx&lang=en-US" ;;
        *) return 1 ;;
    esac
    mkdir -p "$at" "$work/apps" && curl -sSfL --max-time 400 -o "$at/file" "$url" || return 1
    if [ "$1" = edge ]; then
        /usr/sbin/pkgutil --expand-full "$at/file" "$at/out" && cp -R "$(find "$at/out" -maxdepth 5 -name "$name.app" -type d | head -1)" "$work/apps/"
    else
        mkdir "$at/disk" && yes | /usr/bin/hdiutil attach -quiet -nobrowse -readonly -mountpoint "$at/disk" "$at/file" > /dev/null
        cp -R "$at/disk/$name.app" "$work/apps/"
        /usr/bin/hdiutil detach -quiet -force "$at/disk"
    fi
    binary="$work/apps/$name.app/Contents/MacOS/$name"
    [ -x "$binary" ] || binary="$work/apps/$name.app/Contents/MacOS/$(/usr/bin/plutil -extract CFBundleExecutable raw "$work/apps/$name.app/Contents/Info.plist")"
    [ -x "$binary" ] && echo "BROWSER $1 $(/usr/bin/plutil -extract CFBundleShortVersionString raw "$work/apps/$name.app/Contents/Info.plist")"
}
