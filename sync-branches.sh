#!/usr/bin/bash

# Usage example:
# sync-branches.sh username f44

# NOTE: Requires ripgrep

SYNC_CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/terra-scripts/sync-branches.conf"
CONFIG_DIR="$(dirname $SYNC_CONFIG_FILE)"

# Make the config file if it doesn't exist.
# This assumes you aren't using any method but HTTPS or SSH. Don't do something silly.
# Uses Bash substitutions to be case insensitive. https/HTTPS/hTtPs would all work. I don't know why you'd do the last one.
if [[ ! -f "$SYNC_CONFIG_FILE" ]]; then
  if [[ ! -d "$CONFIG_DIR" ]]; then
    mkdir -p "$CONFIG_DIR"
  fi
  echo "METHOD=''" > "$SYNC_CONFIG_FILE"
fi

. "$SYNC_CONFIG_FILE"

if [[ "$1" == "-h" || "$1" == "--help" ]]; then
    echo "Creates a branch sync pull request for when automatic bumps are out of sync across branches, or multiple backports are failing, by cloning terrapkg/packages over HTTPS, for a given release branch."
    echo "Usage:    sync-branches [--help | -h] <username> <branch> [-x]"
    exit 0
fi


if [[ "$3" == "-x" ]]; then
  set -x
fi

NAME="$1"
BRANCH="$2"
WORKDIR="$HOME/git/terra"
SYNC="sync-$BRANCH"
SYNCBRANCH="$NAME/chore/$SYNC"
SYNCDIR="$WORKDIR/frawhide-sync"
if [[ "${METHOD@U}" == "SSH" ]]; then
CLONE="git clone --recurse-submodules -j$(nproc) git@github.com:terrapkg/packages.git -b $BRANCH $SYNC"
elif [[ "${METHOD@U}" == "HTTPS" || "$METHOD" == "" ]]; then
CLONE="git clone --recurse-submodules -j$(nproc) https://github.com/terrapkg/packages.git -b $BRANCH $SYNC"
else
echo -e '\e[31mERROR:\e[0m Unrecognized clone method. Must be a value of "ssh", "https", or blank for HTTPS fallback.'
exit 1
fi

function clean_files() {
for file in $(rg updbranch --files-with-matches --glob '!backup/'); do
DIRNAME=$(dirname $file)
BASENAME=$(basename $DIRNAME)
DIR=$(echo $DIRNAME | sed "s|/$BASENAME||g")
mkdir -p backup/$DIR
mv $DIRNAME backup/$DIR
done
for file in $(rg terra\\\\$releasever --files-with-matches --glob '!backup/'); do
DIRNAME=$(dirname $file)
mkdir -p backup/$DIRNAME
mv $file -t backup/$DIRNAME
done
for file in $(rg fedora\/\\\\$releasever --files-with-matches --glob '!backup/'); do
DIRNAME=$(dirname $file)
mkdir -p backup/$DIRNAME
mv $file -t backup/$DIRNAME
done
}

if [[ ! -d "$WORKDIR" ]]; then
  mkdir -p $WORKDIR
fi

if [[ "$PWD" != "$WORKDIR" ]]; then
  cd $WORKDIR
fi

if [[ ! -d "$SYNCDIR" ]]; then
  if [[ "${METHOD@U}" == "SSH" ]]; then
    git clone --recurse-submodules -j$(nproc) git@github.com:terrapkg/packages.git -b frawhide "$SYNCDIR"
  else
    git clone --recurse-submodules -j$(nproc) https://github.com/terrapkg/packages.git -b frawhide "$SYNCDIR"
  fi
  pushd $SYNCDIR
  clean_files
  popd
else
  pushd $SYNCDIR
  git pull --no-edit
  popd
fi

$CLONE || { rm -rf $SYNC && $CLONE; }

pushd $SYNC
git checkout -b $SYNCBRANCH
clean_files
rm -rf anda/
cp -pr $SYNCDIR/anda -t $PWD
cp -pr backup/* -t $PWD
rm -rf backup
git add .
git commit -a -m "chore: Sync $BRANCH"
git push origin HEAD:$SYNCBRANCH || git push -f origin HEAD:$SYNCBRANCH
popd
