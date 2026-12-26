#!/bin/bash
# Siloquy uninstaller v9. Run as the user of the released app or private beta.
# No arguments = uninstall immediately, including local History and shared models.
# --check is read-only. --login-only leaves files, images and settings in place.
# --settings-only resets preferences only. A stubborn app plist goes to Trash.
# --dock-only clears Siloquy from pinned and recent apps without uninstalling.
# Moves files to Trash. Resets this app's settings and permission grants.
# No downloads, Finder automation, sudo or system-wide resets.
set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH
umask 077
exec </dev/null
id='com.victorrodrigues.siloquy'
lib="$HOME/Library"
data="$lib/Application Support"
models="$data/FluidAudio/Models"
apps=("/Applications/Siloquy.app" "$HOME/Applications/Siloquy.app")
items=(
  "$data/$id" "$data/Siloquy"
  "$models/parakeet-tdt-0.6b-v2" "$models/parakeet-tdt-0.6b-v3" "$models/silero-vad"
  "$lib/Caches/$id" "$lib/Caches/Siloquy" "$lib/HTTPStorages/$id"
  "$lib/HTTPStorages/$id.binarycookies" "$lib/WebKit/$id"
  "$lib/Saved Application State/$id.savedState" "$lib/Logs/$id" "$lib/Logs/Siloquy"
)
stop() { printf '%s\n' "$*" >&2; exit 1; }

# Older macOS versions ship Perl but may not have timeout.
bounded() {
  local limit="$1"
  shift
  if [[ -x /usr/bin/timeout ]]; then
    /usr/bin/timeout -k 2 "$limit" "$@"
  elif [[ -x /usr/bin/perl ]]; then
    /usr/bin/perl -e 'alarm shift; exec @ARGV or die $!' "$limit" "$@"
  else
    return 127
  fi
}
login_item() {
  bounded 15 /usr/bin/osascript -l JavaScript - "$1" "$id" <<'LOGIN_JS'
ObjC.import("Foundation")
ObjC.import("CoreServices")
// Use the public legacy login list if available. Some modern entries only
// show in System Settings. Never remove an item by display name alone.
ObjC.bindFunction("LSSharedFileListCopySnapshot", ["id", ["void *","void *"]])
ObjC.bindFunction("LSSharedFileListItemCopyDisplayName", ["id", ["id"]])
ObjC.bindFunction("LSSharedFileListItemCopyResolvedURL", ["id", ["id","unsigned int","void *"]])
ObjC.bindFunction("LSSharedFileListItemRemove", ["int", ["void *","id"]])
function run(args) {
    const list = $.LSSharedFileListCreate(null, $.kLSSharedFileListSessionLoginItems, null)
    if (!list) return "review"
    const items = $.LSSharedFileListCopySnapshot(list, null)
    if (!items || items.isNil() || !Number.isInteger(+items.count)) return "review"
    const verified = []
    let unclear = false
    for (let i=0; i<+items.count; i++) {
        const item = items.objectAtIndex(i)
        const name = ObjC.unwrap($.LSSharedFileListItemCopyDisplayName(item))
        if (!/^Siloquy(\.app)?$/i.test(name)) continue
        // 3 = do not prompt and do not mount missing volumes.
        const url = $.LSSharedFileListItemCopyResolvedURL(item, 3, null)
        if (!url || url.isNil() || !url.isFileURL) { unclear = true; continue }
        const file = url.path.stringByAppendingPathComponent("Contents/Info.plist")
        const info = $.NSDictionary.dictionaryWithContentsOfFile(file)
        if (!info || info.isNil() || ObjC.unwrap(info.objectForKey("CFBundleIdentifier")) !== args[1]) {
            unclear = true
            continue
        }
        verified.push(item)
    }
    if (args[0] === "remove") {
        let failed = false
        for (const item of verified) {
            if ($.LSSharedFileListItemRemove(list, item) !== 0) failed = true
        }
        if (failed) return "failed"
    }
    if (unclear) return "unresolved"
    return verified.length ? "matched" : "none"
}
LOGIN_JS
}
exists() { [[ -e "$1" || -L "$1" ]]; }

warn() { printf 'Incomplete — %s\n' "$*" >&2; failed=1; }
note() { printf 'Note — %s\n' "$*" >&2; }

# Never follow a redirected Library, app, model tree or executable.
safe_path() {
  local p="$1"
  while [[ -n "$p" && "$p" != / ]]; do
    [[ ! -L "$p" ]] || return 1
    p=${p%/*}
  done
}
app_id() { plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null; }
is_app() {
  safe_path "$1/Contents/Info.plist" && [[ -d "$1" && "$(app_id "$1")" == "$id" ]]
}
account_home() {
  bounded 10 osascript -l JavaScript -e 'ObjC.import("Foundation"); ObjC.unwrap($.NSHomeDirectoryForUser($.NSUserName()))'
}

# Process names are identical in Dev, production and copies running from a DMG.
# Check the executable, owner and bundle again immediately before any signal.
# 1 means a different app or an exited process. 2 means we cannot tell.
process_app() {
  local line exe identifier
  line=$(ps -ww -p "$1" -o uid=,comm= 2>/dev/null) || return 1
  [[ "$line" =~ ^[[:space:]]*([0-9]+)[[:space:]]+(/.*\.app)/Contents/MacOS/Siloquy$ ]] || return 2
  exe=${BASH_REMATCH[2]}
  [[ "${BASH_REMATCH[1]}" == "$EUID" ]] || return 1
  safe_path "$exe/Contents/Info.plist" || return 2
  identifier=$(app_id "$exe") || return 2
  [[ -n "$identifier" ]] || return 2
  [[ "$identifier" == "$id" ]] || return 1
  printf '%s\n' "$exe"
}
running() {
  local pids rc pid path
  pids=$(pgrep -x -u "$EUID" Siloquy); rc=$?
  [[ $rc == 1 ]] && return 0
  [[ $rc == 0 ]] || return 1
  for pid in $pids; do
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    path=$(process_app "$pid"); rc=$?
    [[ $rc == 1 ]] && continue
    [[ $rc == 0 ]] || { echo "Cannot identify Siloquy process $pid." >&2; return 1; }
    printf '%s\n' "$pid"
  done
}
ask_quit() {
  bounded 6 osascript -l JavaScript - "$id" <<'QUIT_JS'
ObjC.import("AppKit")
function run(args) {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(args[0])
    for (let i=0; i<Number(apps.count); i++) {
        const app = apps.objectAtIndex(i)
        if (ObjC.unwrap(app.bundleIdentifier) === args[0]) app.terminate
    }
}
QUIT_JS
}
signal_app() {
  local path
  path=$(process_app "$2") || return 0
  kill "-$1" "$2" 2>/dev/null || true
}
wait_for_exit() {
  local n pids
  for ((n=0; n<$1; n++)); do
    pids=$(running) || return 1
    [[ -n "$pids" ]] || return 0
    sleep 0.25
  done
  return 1
}
close_app() {
  local pids pid signal
  pids=$(running) || return 1
  [[ -n "$pids" ]] || return 0
  echo "Quitting Siloquy…"
  ask_quit >/dev/null 2>&1 || true
  wait_for_exit 24 && return 0
  for signal in TERM KILL; do
    pids=$(running) || return 1
    for pid in $pids; do signal_app "$signal" "$pid"; done
    wait_for_exit 8 && return 0
  done
  return 1
}

# Only consider a single mounted filesystem on a read-only disk image.
# No matching against /Volumes alone, and no ejection of physical disks.
image_mounts() {
  bounded 15 hdiutil info -plist | bounded 20 osascript -l JavaScript -e '
ObjC.import("Foundation")
function run() {
    const bytes = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile
    const plist = $.NSPropertyListSerialization.propertyListWithDataOptionsFormatError(bytes, 0, null, null)
    const images = ObjC.deepUnwrap(plist).images
    if (!Array.isArray(images)) throw Error("No disk image list")
    const paths = []
    for (const image of images) {
        const mounts = image["system-entities"].filter(e => e["mount-point"])
        if (mounts.length !== 1 || image.writeable !== false) continue
        const path = mounts[0]["mount-point"]
        if (/^\/Volumes\/Siloquy(?:[ ._-][^\/\x00-\x1f]*)?$/.test(path) && !/[\r\n]/.test(path))
            paths.push(path)
    }
    return paths.join("\n")
}'
}
is_installer() {
  is_app "$1/Siloquy.app" && [[ "$(readlink "$1/Applications" 2>/dev/null)" == /Applications ]]
}
detach_image() { bounded 35 hdiutil detach "$1" -quiet "${@:2}" </dev/null; }
eject_installers() {
  local mounts path current
  mounts=$(image_mounts) || { warn "Could not inspect mounted disk images."; return; }
  while IFS= read -r path; do
    [[ -n "$path" ]] && is_installer "$path" || continue
    echo "Ejecting $path"
    if ! detach_image "$path" 2>/dev/null; then
      sleep 1
      current=$(image_mounts) || { warn "Could not recheck $path."; continue; }
      # A busy Finder window may retain the read-only installer.
      if grep -Fqx -- "$path" <<<"$current" && is_installer "$path"; then
        detach_image "$path" -force 2>/dev/null || true
      fi
    fi
    if is_installer "$path"; then warn "Installer still mounted at $path"; fi
  done <<<"$mounts"
}

# Use the native SMAppService command only when a signed, installed version
# advertises it. Invoking an older executable would reopen the whole app.
supports_login_removal() {
  [[ "$(plutil -extract SiloquyLoginRemovalVersion raw -o - "$1/Contents/Info.plist" 2>/dev/null)" == 1 ]]
}
# macOS 27 can return SMAppServiceErrorDomain 1 for a never-registered
# main app. Only accept that error if the system service explicitly says
# the record was absent for this helper's exact request. Missing, redacted
# or unfamiliar logs are inconclusive. Never dump them to disk or stdout.
login_record_absent() {
  local pid="$1" request response predicate result
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
  request="unregisterLaunchItem: pid=$pid, uid=$EUID, type=app, url=(null)"
  response="unregisterItem: failed, id=2.$id, code="
  predicate="process == \"backgroundtaskmanagementd\" AND subsystem == \"com.apple.backgroundtaskmanagement\" AND (eventMessage == \"$request\" OR eventMessage BEGINSWITH \"$response\")"
  result=$(bounded 8 /usr/bin/log show --last 20s --style ndjson --predicate "$predicate" |
    bounded 10 osascript -l JavaScript -e '
ObjC.import("Foundation")
function run(args) {
    const data = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile
    const lines = ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding))
    const events = lines.split("\n").filter(Boolean).map(line => JSON.parse(line))
    const requests = events.filter(e => e.eventMessage === args[0])
    if (requests.length !== 1) return "unknown"
    const req = requests[0]
    if (!req.bootUUID || !req.processID || !Number.isSafeInteger(req.activityIdentifier) ||
        req.activityIdentifier <= 0) return "unknown"
    const replies = events.filter(e => e !== req && e.bootUUID === req.bootUUID &&
        e.processID === req.processID && e.activityIdentifier === req.activityIdentifier)
    if (replies.length !== 1 || events.indexOf(req) >= events.indexOf(replies[0])) return "unknown"
    return replies[0].eventMessage === args[1] + "record not found (-95)" ? "absent" : "unknown"
}' "$request" "$response") || return 1
  [[ "$result" == absent ]]
}
unregister_login() {
  local exe="$1/Contents/MacOS/Siloquy" output rc=0 pid message
  is_app "$1" && safe_path "$exe" && [[ -x "$exe" ]] || return 66
  bounded 30 codesign --verify --strict -R='anchor apple generic and identifier "com.victorrodrigues.siloquy" and certificate leaf[subject.OU] = "9N354A3UZK"' "$1" 2>/dev/null || return 77
  # We run from / so the installer can be detached. Instrumented libraries
  # mustn't try to write default.profraw there. Keep all helper errors visible.
  # exec preserves the PID printed by the shell, including under timeout.
  output=$(LLVM_PROFILE_FILE=/dev/null bounded 15 /bin/sh -c '
    printf "%s\n" "$$"
    exec "$1" --siloquy-unregister-login
  ' Siloquy "$exe" </dev/null 2>&1) || rc=$?
  pid=${output%%$'\n'*}
  message=${output#"$pid"}
  message=${message#$'\n'}
  if [[ ! "$pid" =~ ^[1-9][0-9]*$ ]]; then message="$output"; fi
  if [[ $rc == 1 && "$message" == "Launch at Login — service lookup failed (SMAppServiceErrorDomain 1)." ]] &&
     login_record_absent "$pid" 2>/dev/null; then
    return 0
  fi
  [[ -z "$message" ]] || printf '%s\n' "$message" >&2
  return "$rc"
}
remove_login() {
  local app result installed=no supported=no
  local -a retry=()
  for app in "${apps[@]}"; do
    is_app "$app" || continue
    installed=yes
    supports_login_removal "$app" || continue
    supported=yes
    if unregister_login "$app"; then
      echo "Verified no Launch at Login registration for $app."
    else
      result=$?
      case "$result" in
        1) retry+=("$app") ;;
        66|77) warn "Could not verify the signed login helper for $app." ;;
        *) warn "Launch at Login helper failed for $app (exit $result)." ;;
      esac
    fi
  done
  # Resolve and remove legacy items while installed and mounted paths still exist.
  result=$(login_item remove 2>/dev/null) || result=review
  case "$result" in
    matched) echo "Removed the verified login item." ;;
    none) ;;
    failed) warn "macOS declined removal of a Siloquy login item." ;;
    unresolved) warn "An unresolved login item could not be identified safely." ;;
    *) warn "macOS did not return the login-item list." ;;
  esac
  if [[ "$installed" == no ]]; then
    note "No installed Siloquy app to check Launch at Login."
  elif [[ "$supported" == no ]]; then
    note "This copy cannot confirm its own Launch at Login status. Only verifiable login entries can be removed."
  fi
  # Earlier betas check immediately after unregistering. Give macOS time
  # to settle, then use a fresh, reverified process after legacy cleanup.
  if [[ ${#retry[@]} -gt 0 ]]; then
    sleep 1
    for app in "${retry[@]}"; do
      if unregister_login "$app"; then
        echo "Launch at Login is off after rechecking $app."
      else
        result=$?
        warn "Could not confirm login removal for $app (exit $result after retry). Check System Settings → General → Login Items & Extensions."
      fi
    done
  fi
  result=$(login_item check 2>/dev/null) || result=review
  case "$result" in
    none) ;;
    matched) warn "A Siloquy login item remains." ;;
    *) warn "Could not verify the final login list." ;;
  esac
}


# Verify the source disappeared even when the system trash command returns zero.
trash_item() {
  local path="$1"
  safe_path "$path" || { warn "Skipped symbolic link in $path"; return; }
  if [[ -x /usr/bin/trash ]]; then bounded 45 /usr/bin/trash "$path" >/dev/null 2>&1 || true; fi
  if exists "$path" && safe_path "$path"; then
    # Foundation also works on older systems without /usr/bin/trash.
    bounded 45 osascript -l JavaScript - "$path" <<'TRASH_JS' || true
ObjC.import("Foundation")
function run(args) {
    const url = $.NSURL.fileURLWithPath(args[0])
    const error = Ref()
    if (!$.NSFileManager.defaultManager.trashItemAtURLResultingItemURLError(url, null, error))
        throw Error(ObjC.unwrap(error[0].localizedDescription))
}
TRASH_JS
  fi
  if exists "$path"; then
    warn "Could not move to Trash or the item reappeared: $path"
    return 1
  else
    printf 'Moved to Trash: %s\n' "$path"
  fi
}

# Read one exact domain, excluding inherited defaults. Keep preference names
# and values out of the shell and logs. Each verification uses a fresh process.
native_preferences() {
  bounded 12 osascript -l JavaScript - "$id" "$1" "$2" <<'PREFS_JS'
ObjC.import("Foundation")
ObjC.import("CoreFoundation")
// Bridge the dictionary as an object and the user/host constants as CF pointers.
ObjC.bindFunction("CFPreferencesCopyMultiple", ["id", ["void *","id","void *","void *"]])
ObjC.bindFunction("CFPreferencesSetMultiple", ["void", ["void *","id","id","void *","void *"]])
function run(args) {
    const domain = $(args[0])
    const user = $.kCFPreferencesCurrentUser
    const host = args[1] === "host" ? $.kCFPreferencesCurrentHost : $.kCFPreferencesAnyHost
    if (!$.CFPreferencesSynchronize(domain, user, host)) throw Error("Could not refresh settings")
    const entries = $.CFPreferencesCopyMultiple(null, domain, user, host)
    if (!entries || entries.isNil()) throw Error("Could not read settings")
    const keys = entries.allKeys
    const count = Number(keys.count)
    if (!Number.isInteger(count) || count < 0) throw Error("Invalid settings count")
    if (args[2] === "clear" && count > 0) {
        $.CFPreferencesSetMultiple(null, keys, domain, user, host)
        if (!$.CFPreferencesSynchronize(domain, user, host)) throw Error("Could not save settings")
    }
    return count
}
PREFS_JS
}

# Read the exact standard plist independently of the preferences service.
# Missing, empty, unreadable and populated files are different outcomes.
# Keep keys and values out of the shell and logs.
standard_file_count() {
  local path="$lib/Preferences/$id.plist"
  safe_path "$path" && [[ -x "$lib" ]] || return 1
  if ! exists "$path"; then
    [[ -x "$lib/Preferences" || ! -e "$lib/Preferences" ]] || return 1
    echo absent
    return
  fi
  [[ -f "$path" && -r "$path" ]] || return 1
  bounded 12 osascript -l JavaScript - "$path" <<'PLIST_JS'
ObjC.import("Foundation")
function run(args) {
    const saved = $.NSDictionary.dictionaryWithContentsOfFile(args[0])
    if (!saved || saved.isNil()) throw Error("Unreadable preference file")
    return Number(saved.count)
}
PLIST_JS
}

# All three reset methods can report success while the same settings remain
# on disk. Only move the exact, user-owned file after both reads agree.
# Never restart the shared preferences service or touch ByHost or Dev files.
recover_standard_file() {
  local path="$lib/Preferences/$id.plist" expected="$1" pids current
  pids=$(running) && [[ -z "$pids" ]] || {
    warn "Cannot confirm Siloquy is closed. Left the preferences file in place."
    return 1
  }
  current=$(standard_file_count 2>/dev/null) && [[ "$current" == "$expected" ]] || {
    warn "The preferences file changed during cleanup. Left it in place."
    return 1
  }
  if ! safe_path "$path" || [[ ! -f "$path" || ! -O "$path" ]] ||
     [[ "$(stat -f '%l' "$path" 2>/dev/null)" != 1 ]]; then
    warn "Cannot safely move $path. Expected a regular file owned by this account with one link."
    return 1
  fi
  note "macOS and the preferences file both still report $expected keys. Moving the file to Trash."
  trash_item "$path"
}

preferences_for_scope() {
  local action="$1" scope="$2" label="$3" count rc attempt disk=absent
  shift 3
  if [[ "$action" == check ]]; then
    count=$(native_preferences "$scope" check); rc=$?
    if [[ $rc != 0 || ! "$count" =~ ^[0-9]+$ ]]; then
      warn "Could not read $label settings (exit $rc)."
    else
      echo "Saved $label settings: $count"
    fi
    if [[ "$scope" == standard ]]; then
      if disk=$(standard_file_count 2>/dev/null) && [[ "$disk" =~ ^(absent|[0-9]+)$ ]]; then
        echo "Standard preferences file (keys on disk): $disk"
      else
        warn "Could not read $lib/Preferences/$id.plist."
      fi
    fi
    return
  fi

  # Require two clean reads. A last write at quit can arrive after the
  # first successful reset. Keep all fallbacks scoped to this user and app.
  local clean=no recovered=no
  native_preferences "$scope" clear >/dev/null || note "Native reset failed for $label settings. Retrying."
  for attempt in first settle delete replace settle confirm recover recheck; do
    if [[ "$attempt" == confirm && "$clean" == no ]]; then continue; fi
    if [[ "$attempt" == recover ]]; then
      [[ "$scope" == standard && "$rc" == 0 && "$count" =~ ^[1-9][0-9]*$ ]] || break
      if [[ "$count" == "$disk" ]]; then
        recover_standard_file "$count" || return
      elif [[ "$disk" != absent && "$disk" != 0 ]]; then
        break
      fi
      # The preferences service can still return keys after the file moves.
      # An exact-domain defaults export refreshed that view on macOS 27.2.1.
      # Discard its output and still require two independent clean reads.
      bounded 12 defaults export "$id" - >/dev/null 2>&1 || note "Could not refresh the standard settings view."
      recovered=yes
      clean=no
    fi
    if [[ "$clean" == no ]]; then
      case "$attempt" in
        delete)
          bounded 12 defaults "$@" delete "$id" >/dev/null 2>&1 || note "Could not delete $label settings with defaults."
          ;;
        replace)
          if [[ "$scope" == standard ]]; then
            bounded 12 defaults write "$id" '{}' >/dev/null 2>&1 || note "Could not replace standard settings."
          else
            native_preferences "$scope" clear >/dev/null || note "Could not retry Mac-specific settings."
          fi
          ;;
      esac
    fi
    case "$attempt" in
      first) ;;
      settle|confirm) sleep 0.5 ;;
      *) sleep 1 ;;
    esac
    count=$(native_preferences "$scope" check); rc=$?
    if [[ "$scope" == standard ]]; then
      disk=$(standard_file_count 2>/dev/null) || disk=unreadable
      [[ "$disk" =~ ^(absent|[0-9]+)$ ]] || disk=unreadable
    fi
    if [[ $rc == 0 && "$count" == 0 && ( "$disk" == absent || "$disk" == 0 ) ]]; then
      if [[ "$clean" == yes ]]; then
        echo "Verified no $label Siloquy settings remain."
        return
      fi
      clean=yes
    else
      clean=no
    fi
  done
  if [[ $rc != 0 || ! "$count" =~ ^[0-9]+$ ]]; then
    warn "Could not read $label settings after reset (exit $rc)."
  elif [[ "$disk" == unreadable ]]; then
    warn "Could not verify $lib/Preferences/$id.plist. macOS reports $count standard keys."
  elif [[ "$recovered" == yes && "$disk" =~ ^[1-9][0-9]*$ ]]; then
    warn "Siloquy’s preferences file reappeared with $disk keys during verification."
  elif [[ "$recovered" == yes && "$count" == 0 ]]; then
    warn "Only the last check was clear. Could not confirm a stable reset."
  elif [[ "$scope" == standard && "$count" != "$disk" ]]; then
    warn "Standard settings disagree. macOS key count: $count. Preferences file: $disk. A clean reset is unconfirmed."
  else
    warn "Siloquy preference keys still reported by macOS ($label): $count"
  fi
  if [[ "$scope" == standard ]]; then note "Standard preferences file: $lib/Preferences/$id.plist"; fi
}

preferences() {
  if ! safe_path "$lib/Preferences/$id.plist" || ! safe_path "$lib/Preferences/ByHost"; then
    warn "Skipped redirected preferences."
    return
  fi
  preferences_for_scope "$1" standard standard
  preferences_for_scope "$1" host Mac-specific -currentHost
}

# Keep the other tiles as native objects, including their binary bookmarks.
# Only write changed lists. Never replace the entire Dock preference domain.
dock_entries() {
  bounded 12 osascript -l JavaScript - "$id" "$1" "${apps[@]}" <<'DOCK_JS'
ObjC.import("Foundation")
ObjC.import("CoreFoundation")
ObjC.bindFunction("CFPreferencesCopyMultiple", ["id", ["id","id","void *","void *"]])
ObjC.bindFunction("CFPreferencesSetMultiple", ["void", ["id","void *","id","void *","void *"]])
function run(args) {
    const domain = $("com.apple.dock")
    const user = $.kCFPreferencesCurrentUser, host = $.kCFPreferencesAnyHost
    const keys = ["persistent-apps", "recent-apps"]
    function load() {
        if (!$.CFPreferencesSynchronize(domain, user, host)) throw Error("Could not refresh Dock settings")
        const entries = $.CFPreferencesCopyMultiple($(keys), domain, user, host)
        if (!entries || entries.isNil()) throw Error("Could not read Dock settings")
        return entries
    }
    function field(obj, key) {
        if (!obj || obj.isNil() || !obj.isKindOfClass($.NSDictionary)) return null
        const value = obj.objectForKey(key)
        return value && !value.isNil() ? value : null
    }
    function matches(tile) {
        const data = field(tile, "tile-data")
        const identifier = field(data, "bundle-identifier")
        if (identifier) return ObjC.unwrap(identifier) === args[0]
        // Older broken shortcuts can lose their ID. Require both the label
        // and a missing, exact installation path. Don't resolve bookmarks.
        const label = field(data, "file-label")
        const raw = field(field(data, "file-data"), "_CFURLString")
        if (!label || !raw || !raw.isKindOfClass($.NSString) ||
            !["Siloquy", "Siloquy.app"].includes(ObjC.unwrap(label))) return false
        const url = $.NSURL.URLWithString(raw)
        if (!url || url.isNil() || !url.isFileURL || ObjC.unwrap(url.host)) return false
        const path = ObjC.unwrap(url.path)
        return args.slice(2).includes(path) && !$.NSFileManager.defaultManager.fileExistsAtPath(path)
    }
    const original = load()
    const changes = $.NSMutableDictionary.alloc.init
    let count = 0
    for (const key of keys) {
        const list = field(original, key)
        if (!list) continue
        if (!list.isKindOfClass($.NSArray)) throw Error("Unknown Dock layout")
        const kept = list.mutableCopy
        for (let i = Number(list.count) - 1; i >= 0; i--) {
            if (!matches(list.objectAtIndex(i))) continue
            kept.removeObjectAtIndex(i)
            count++
        }
        if (Number(kept.count) === Number(list.count)) continue
        if (args[1] === "clear" && $.CFPreferencesAppValueIsForced($(key), domain))
            throw Error("Dock layout is managed")
        changes.setObjectForKey(kept, key)
    }
    if (args[1] === "clear" && count > 0) {
        if (!original.isEqualToDictionary(load())) throw Error("Dock layout changed during cleanup")
        $.CFPreferencesSetMultiple(changes, null, domain, user, host)
        if (!$.CFPreferencesSynchronize(domain, user, host)) throw Error("Could not save Dock settings")
    }
    return count
}
DOCK_JS
}

# macOS relaunches the Dock. Limit the refresh to this user's system process.
refresh_dock() {
  local pids pid line rc n
  pids=$(pgrep -x -u "$EUID" Dock); rc=$?
  [[ $rc == 1 ]] && return 0
  [[ $rc == 0 ]] || return 1
  for pid in $pids; do
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    line=$(ps -ww -p "$pid" -o uid=,comm= 2>/dev/null) || continue
    [[ "$line" =~ ^[[:space:]]*([0-9]+)[[:space:]]+/System/Library/CoreServices/Dock\.app/Contents/MacOS/Dock$ ]] || continue
    [[ "${BASH_REMATCH[1]}" == "$EUID" ]] || continue
    kill -TERM "$pid" || return 1
    for ((n=0; n<20; n++)); do
      sleep 0.25
      kill -0 "$pid" 2>/dev/null || break
    done
    [[ $n -lt 20 ]] || return 1
    sleep 1
  done
}

dock_cleanup() {
  local count remaining
  safe_path "$lib/Preferences/com.apple.dock.plist" || { warn "Skipped redirected Dock settings."; return; }
  count=$(dock_entries "$1") && [[ "$count" =~ ^[0-9]+$ ]] ||
    { warn "Could not inspect or update the Dock."; return; }
  if [[ "$1" == check ]]; then
    echo "Saved Siloquy Dock entries: $count"
  elif [[ "$count" != 0 ]]; then
    refresh_dock || { warn "Could not refresh the Dock."; return; }
    remaining=$(dock_entries check) && [[ "$remaining" == 0 ]] ||
      { warn "Could not verify removal of Siloquy from the Dock."; return; }
    echo "Removed Siloquy from the Dock."
  else
    echo "No saved Siloquy Dock entries."
  fi
}

reset_privacy() {
  bounded 15 tccutil reset All "$id" >/dev/null 2>&1
}

# Entry point. Reject an unexpected home directory, including sudo or a shell
# pointed at someone else's profile. Leave a mounted installer's working directory.
[[ $# -le 1 ]] || stop "Too many arguments."
mode=${1-uninstall}
case "$mode" in
  --check|--login-only|--settings-only|--dock-only|uninstall) ;;
  *) stop "Use --check, --login-only, --settings-only, --dock-only or no arguments." ;;
esac
[[ "$(uname -s)" == Darwin && $EUID != 0 && "$HOME" == /* && "$HOME" != / &&
   -O "$HOME" && -d "$lib" && "$(account_home)" == "$HOME" ]] ||
  stop "Run from your own macOS account without sudo."
safe_path "$lib" || stop "Cannot verify your Library folder."
cd / || stop "Cannot leave the current directory."
set -o pipefail
failed=0
echo "Siloquy uninstaller v9"
if [[ "$mode" == --check ]]; then
  for path in "${apps[@]}" "${items[@]}"; do
    if exists "$path"; then printf 'Found %s\n' "$path"; fi
  done
  pids=$(running) || warn "Cannot check running copies."
  [[ -z "$pids" ]] || echo "Siloquy is running."
  mounts=$(image_mounts) || warn "Could not inspect mounted disk images."
  while IFS= read -r path; do
    if [[ -n "$path" ]] && is_installer "$path"; then echo "Mounted installer: $path"; fi
  done <<<"$mounts"
  preferences check
  dock_cleanup check
  echo "Login list (legacy): $(login_item check 2>/dev/null || echo unavailable)"
  echo "Read-only check finished."
  exit "$failed"
fi
if [[ "$mode" == --dock-only ]]; then
  pids=$(running) || stop "Could not check for running copies. Dock left alone."
  [[ -z "$pids" ]] || stop "Siloquy is running. Dock left alone."
  dock_cleanup clear
  exit "$failed"
fi
if [[ "$mode" == --login-only ]]; then
  remove_login
  exit "$failed"
fi
if [[ "$mode" == --settings-only ]]; then
  pids=$(running) || stop "Could not check for running copies. Settings were left alone."
  [[ -z "$pids" ]] || stop "Siloquy is running. Settings were left alone."
  preferences clear
  [[ "$failed" == 0 ]] || stop "Settings reset incomplete. See the messages above."
  echo "Settings reset complete."
  exit 0
fi

# A live recorder can write preferences back or recreate a partially moved store.
close_app || stop "Cannot confirm Siloquy has stopped. Local data was left in place."
remove_login
has_app=no
for app in "${apps[@]}"; do
  if is_app "$app"; then has_app=yes; fi
done
# Reset before removing the bundle or ejecting an installer. Orphaned data
# may remain after macOS has already forgotten the app's identity.
if ! reset_privacy; then
  if [[ "$has_app" == yes ]]; then
    warn "macOS did not reset Siloquy's privacy permissions."
  else
    note "No installed bundle. macOS could not confirm a privacy reset."
  fi
fi
eject_installers
close_app || stop "Siloquy restarted and could not be stopped. Local data was left in place."
for app in "${apps[@]}"; do
  exists "$app" || continue
  if is_app "$app"; then trash_item "$app"; else warn "Unrecognised app left alone at $app"; fi
done
for app in "${apps[@]}"; do
  if exists "$app"; then stop "An app is still installed at $app. Local data was left in place."; fi
done
close_app || stop "Could not verify that Siloquy is closed. Local data was left in place."
dock_cleanup clear
preferences clear
for path in "${items[@]}"; do
  exists "$path" || continue
  trash_item "$path"
done
for path in "${apps[@]}" "${items[@]}"; do
  if exists "$path"; then warn "Still present: $path"; fi
done
pids=$(running) || warn "Cannot verify the final process state."
[[ -z "$pids" ]] || warn "A copy of Siloquy is still running."
[[ "$failed" == 0 ]] || stop "Uninstall incomplete. See the messages above."
echo "Siloquy is absent from both Applications folders. Local cleanup complete."

