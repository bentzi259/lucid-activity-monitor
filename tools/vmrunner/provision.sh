#!/bin/zsh
# One-time: walk macOS 26 Setup Assistant on a freshly installed VM (no human), then enable SSH/sudo/autologin/no-sleep.
# Usage: vmrunner install; tools/vmrunner/provision.sh; then `vmrunner snapshot clean`.
# Coordinates are for the default 1280x800 window (screenshot coords incl. 32px title bar). Screens were verified on macOS 26.6.2.
set -e
V=${VMRUNNER:-$(dirname $0)/.build/arm64-apple-macosx/release/vmrunner}
SHOTS=~/LucidVMs/shots; mkdir -p $SHOTS ~/LucidVMs/ssh
KEY=~/LucidVMs/ssh/id_ed25519
[ -f $KEY ] || ssh-keygen -q -t ed25519 -N "" -C lucid-vm -f $KEY
shot(){ $V screenshot $SHOTS/prov-$1.png >/dev/null; }
clear_field(){ $V click $1 $2 >/dev/null; $V key end >/dev/null; for i in $(seq 1 30); do $V key delete >/dev/null; done; }
cd ~/LucidVMs; nohup nice -n 10 $V run --background > run.log 2>&1 &
sleep 60
$V click 640 714; sleep 4                       # "hello" -> language list
$V click 640 375; sleep 1; $V click 1006 702; sleep 15   # English, arrow
$V click 955 694; sleep 10                      # country (United States)
$V click 423 604; sleep 1; $V click 955 694; sleep 10    # transfer: set up as new
$V click 955 694; sleep 8                       # written/spoken languages
$V click 955 694; sleep 8                       # accessibility: Not Now
$V click 955 694; sleep 10; shot account        # data & privacy -> Create account
clear_field 640 390; $V type tester; clear_field 640 424; $V type tester
clear_field 525 493; $V type tester; clear_field 750 493; $V type tester
$V click 423 554                                # untick Apple-account reset
$V click 955 694; sleep 60                      # creating account
$V click 350 694; sleep 2; $V click 368 748; sleep 3; $V click 698 535; sleep 8   # skip Apple Account
$V click 955 694; sleep 3; $V click 698 506; sleep 10     # terms: agree
$V click 640 606; sleep 8                       # age: adult
$V click 955 694; sleep 3; $V click 640 470; sleep 10     # location: don't use
$V click 955 694; sleep 8                       # time zone
$V click 423 414; $V click 955 694; sleep 8     # analytics: untick, continue
$V click 811 694; sleep 8                       # screen time: set up later
$V click 811 694; sleep 3; $V click 698 495; sleep 12     # FileVault: not now
$V click 955 694; sleep 12                      # appearance
$V click 362 694; sleep 25                      # updates: only download
$V click 640 714; sleep 15; shot desktop        # "welcome" -> Get Started
# Terminal via Spotlight, then configure
$V click 1069 46; sleep 2; $V type Terminal; sleep 1; $V key return; sleep 6
$V type "echo tester | sudo -S -v 2>/dev/null; mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '$(cat $KEY.pub)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys; echo 'tester ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/tester >/dev/null; sudo chmod 440 /etc/sudoers.d/tester; echo S1"; $V key return; sleep 5
# (systemsetup -setremotelogin needs Full Disk Access; launchctl does not)
$V type "sudo launchctl enable system/com.openssh.sshd; sudo launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist; sudo sysadminctl -autologin set -userName tester -password tester; sudo pmset -a sleep 0 displaysleep 0 disksleep 0; defaults write com.apple.screensaver idleTime 0; sysadminctl -screenLock off -password tester; defaults write -g NSQuitAlwaysKeepsWindows -bool false; echo S2"; $V key return; sleep 15
$V wait-ssh --timeout 120
$V ssh 'pkill -x Terminal; rm -rf ~/.zsh_sessions ~/Library/Saved\ Application\ State/com.apple.Terminal.savedState; sudo shutdown -h now' || true
echo "provisioned; wait for VM to stop, then: vmrunner snapshot clean"
