#!/usr/bin/env bash
# project-init.sh: where a project's container files go — into a folder of their own, beside
# the project, or into the project: which folder is proposed, which are refused, the question
# and its options, and a second run in each layout.
#
# "Inside" is asked of the file system, folder by folder on the way up, and not of the text of
# a path: a link, or a disk that ignores case, spells one folder in two ways.
# shellcheck disable=SC2034  # what check() gets is evaluated there
# shellcheck source=tests/lib-project-init.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-project-init.sh"

# ── proj_holds ───────────────────────────────────────────────────────────────
newworld; D="$W/dev"; P="$D/bookstore"; mkdir -p "$P/src"; ln -s "$P" "$W/link"; ln -s "$P/src" "$W/deep"
holds() { fn proj_holds "$1" "$2"; [[ "$rc" == 0 ]]; }
check "a folder holds itself" 'holds "$P" "$P"'
check "  … what lies in it, there or not yet" 'holds "$P" "$P/src" && holds "$P" "$P/a/b"'
check "  … by a link to it" 'holds "$P" "$W/link" && holds "$P" "$W/link/a/b"'
check "  … by a link to a folder in it, which the text of the path does not tell" 'holds "$P" "$W/deep/x"'
check "  … and not its parent, or a neighbour whose name starts the same way" \
  '! holds "$P" "$D" && ! holds "$P" "$D/bookstore-2/x" && ! holds "$P" "/"'

# ── The folder that is proposed ──────────────────────────────────────────────
proposed() { fn init_folder_proposal "$1"; }
proposed "$P"
check "the first proposal is workspace/<project> beside the project" '[[ "$rc|$out" == "0|$D/workspace/bookstore" ]]' "$rc|$out $err"
mkdir -p "$D/api"; reg "$D/boxes/api" "$D/api"; proposed "$P"
check "a setup of a neighbour in a folder of its own is taken as the pattern" '[[ "$out" == "$D/boxes/bookstore" ]]' "$out"
newworld; mkdir -p "$P"; reg "$D/boxes/api-box" "$D/api"; proposed "$P"
check "  … not where its folder and its project have two names" '[[ "$out" == "$D/workspace/bookstore" ]]' "$out"
newworld; mkdir -p "$P"; reg "$W/other/boxes/api" "$W/other/api"; proposed "$P"
check "  … nor where that project lies beside others" '[[ "$out" == "$D/workspace/bookstore" ]]' "$out"
newworld; mkdir -p "$P"; reg "$D/api"; printf '# %s\n\n%s\n' "$D/x" "$D/gone" >> "$PCONF"; proposed "$P"
check "  … nor where its files are in the project; comments and folders that are gone are passed over" '[[ "$rc|$out" == "0|$D/workspace/bookstore" ]]' "$rc|$out $err"
newworld; mkdir -p "$P"; reg "$D/workspace/bookstore" "$W/other/bookstore"; proposed "$P"
check "a folder that has another project's container files is not proposed: the next name is" '[[ "$out" == "$D/workspace/bookstore-2" ]]' "$out"
newworld; mkdir -p "$P"; reg "$D/workspace/bookstore" "$P"; proposed "$P"
check "  … one that has this project's is" '[[ "$out" == "$D/workspace/bookstore" ]]' "$out"
newworld; mkdir -p "$D/mono/apps/shop" "$D/mono/.git"; proposed "$D/mono/apps/shop"
check "for a project in a subfolder of a repository, beside the repository" '[[ "$out" == "$D/workspace/shop" ]]' "$out"
newworld; mkdir -p "$D/mono/apps/shop"; printf 'gitdir: /x\n' > "$D/mono/.git"; proposed "$D/mono/apps/shop"
check "  … also where its .git is a file" '[[ "$out" == "$D/workspace/shop" ]]' "$out"
newworld; mkdir -p "$H/dev/shop" "$H/.git"; proposed "$H/dev/shop"
check "  … but a repository of the whole home folder does not count" '[[ "$out" == "$H/dev/workspace/shop" ]]' "$out"
newworld; mkdir -p "$D/workspace"; proposed "$D/workspace"
check "for a project that is called workspace itself, a folder that is not in it" '[[ "$out" == "$D/containers/workspace" ]]' "$out"
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: a parent folder that cannot be written (running as root)\n'
else
  newworld; mkdir -p "$P"; chmod a-w "$D"; proposed "$P"; chmod u+w "$D"
  check "where nothing can be made beside the project, a folder in the home folder" '[[ "$out" == "$H/workspace/bookstore" ]]' "$out"
fi

# How the questions show a folder: with ~ for the home folder, and for nothing else.
shown() { fn init_tilde "$1"; printf '%s' "$out"; }
check "a folder in the home folder is shown with ~, and one whose name begins as that does is not" \
  '[[ "$(shown "$H") $(shown "$H/dev/x") $(shown "$H-2/x") $(shown "/x$H")" == "~ ~/dev/x $H-2/x /x$H" ]]' "$(shown "$H/dev/x") $(shown "$H-2/x")"

# ── The folders that are refused ─────────────────────────────────────────────
# refused <folder> <what>: with the words of the reason in $words, and nothing made
refused() {
  before="$(cd "$W" && find . | LC_ALL=C sort)"
  fn init_folder_refused "$P" "$1"
  check "$2" '[[ "$rc" == 0 && "$err" == *ERROR:*"$words"* && "$(cd "$W" && find . | LC_ALL=C sort)" == "$before" ]]' "rc=$rc $err"
}
newworld; mkdir -p "$P/src"; ln -s "$P" "$W/link"; ln -s "$P/src" "$W/deep"
words="lies in the project"
refused "$P" "refused: the project itself"
refused "$P/box" "refused: a folder in the project, where an agent could write it"
refused "$W/link/box" "  … by a link to the project"
refused "$W/deep/box" "  … by a link to a folder in it"
words="holds the project"
refused "$D" "refused: a folder that holds the project"
ln -s "$D" "$W/dlink"; words="is a link"
refused "$W/dlink" "refused: a link"
printf 'x\n' > "$W/file"; words="is not a folder"
refused "$W/file" "refused: a file"
words="line break"
refused "$W/a"$'\n'"b" "refused: a name with a line break"
reg "$W/box" "$D/api"; words="has the container files of $D/api"
refused "$W/box" "refused: a folder that has the container files of another project, which is named"
reg "$W/plain"; words="has container files of its own"
refused "$W/plain" "  … or that is a project with its own"
words="folder for the copies"
refused "$H/ai-containers-copies/x" "refused: a folder in the usual folder for the copies, there or not yet"
mkdir -p "$W/cop/shop/.sets"; printf '/x\n' > "$W/cop/shop/.sets/project"
refused "$W/cop/shop/1/box" "  … in one that holds a set"
mkdir -p "$W/cop2"; printf '# noted\n\n%s' "$W/cop2" > "$H/.ai-containers/copies-dirs.conf"
refused "$W/cop2/box" "  … in one that a launch has noted"
mkdir -p "$W/boxes/copies"; printf '%s\n' "$W/boxes/copies" > "$H/.ai-containers/copies-dirs.conf"
refused "$W/boxes" "  … and one that holds such a folder, which no launch with copies would take"
words=".ai-containers"
refused "$H/.ai-containers/x" "refused: a folder among the groups"
refused "$H" "  … and the home folder"
# taken <folder> <what>: not refused, and nothing said
taken() { fn init_folder_refused "$P" "$1"; check "$2" '[[ "$rc" == 1 && -z "$err" ]]' "rc=$rc $err"; }
newworld; mkdir -p "$P" "$W/ws/bookstore"; printf 'mine\n' > "$W/ws/bookstore/compose.yaml"
taken "$W/ws/bookstore" "not refused: a folder that has other files in it"
taken "$W/new/box" "  … one that is not there yet"
mkdir -p "$H/.ai-containers" "$W/copies"; printf '%s\n' "$W/copies" > "$H/.ai-containers/copies-dirs.conf"
taken "$W/new/box" "  … one beside a folder for the copies that is there"; rm "$H/.ai-containers/copies-dirs.conf"
reg "$W/mine" "$P"; taken "$W/mine" "  … one that has the container files of this project"
printf 'SANDBOX_WORKDIR=~/p\n' > "$W/mine/.ai-containers/sandbox.local.env"; ln -s "$P" "$H/p"
taken "$W/mine" "  … also where that is written with ~, by a link"

# ── The question ─────────────────────────────────────────────────────────────
ASK='Where should the container files go?'
P_NEEDS=$'IMAGE_NAME=bookstore-ai-container\nSANDBOX_WORKDIR=..'
workdir_of() { command grep '^SANDBOX_WORKDIR=' "$1/.ai-containers/sandbox.local.env" 2>/dev/null; }
# What sandbox.env says of it: of a folder of its own `..` is never the project, and a launch
# that had lost the line in sandbox.local.env worked there, without a word.
shared_workdir_of() { command grep '^SANDBOX_WORKDIR=' "$1/.ai-containers/sandbox.env" 2>/dev/null; }
ELSEWHERE='# SANDBOX_WORKDIR is in sandbox.local.env, since these container files lie in a folder of their own.'
newworld; mkdir -p "$P/src"; printf 'hi\n' > "$P/README"; git init -q "$P" 2>/dev/null; before="$(files_of "$P")"
N="$D/workspace/bookstore"
wiz_tty "$P"$'\n\n\n'"$REST"
check "at a terminal, Enter twice puts the files into the folder that is proposed" \
  '[[ "$rc" == 0 && -z "$unasked" && -x "$N/.ai-containers/runme.sh" && -f "$N/.ai-containers/sandbox.sh" ]]' "rc=$rc $out"
check "  … the question shows both places" 'says "$ASK" && says "  1) in a folder of their own: $N " && has "  2) in the project:           $P/.ai-containers"' "$out"
check "  … the project stands in sandbox.local.env, once, and nowhere else" \
  '[[ "$(workdir_of "$N")" == "SANDBOX_WORKDIR=$P" && -z "$(shared_workdir_of "$N")" ]]' "$(workdir_of "$N") $(shared_workdir_of "$N")"
check "  … and sandbox.env says where that is" 'command grep -qxF -- "$ELSEWHERE" "$N/.ai-containers/sandbox.env"' "$(< "$N/.ai-containers/sandbox.env")"
check "  … the image has the name of the project" 'command grep -qx "IMAGE_NAME=bookstore-ai-container" "$N/.ai-containers/sandbox.env"'
check "  … the folder is registered, and the project is not" '[[ "$(registered)" == "$N" ]]' "$(registered)"
check "  … nothing in the project has changed, its .gitignore neither" '[[ "$(files_of "$P")" == "$before" ]]' "$(diff <(files_of "$P") <(printf "%s\n" "$before") | head -5)"
check "  … and the end says what to run" 'has "  2. Run: $N/.ai-containers/runme.sh"' "$(tail -3 <<<"$out")"

newworld; mkdir -p "$P"; wiz_tty "$P"$'\n1\n'"$W/x y/box"$'\n'"$REST"
check "the second question takes another folder, with a blank in its name" \
  '[[ "$rc" == 0 && "$(workdir_of "$W/x y/box")" == "SANDBOX_WORKDIR=$P" && "$(registered)" == "$W/x y/box" ]]' "rc=$rc $(registered) $out"
newworld; mkdir -p "$P"; wiz_tty "$P"$'\n1\n'"$P/box"$'\n'"$W/box"$'\n'"$REST"
check "  … and asks again for one that is refused, saying why" '[[ "$rc" == 0 && -z "$unasked" && -d "$W/box/.ai-containers" && ! -e "$P/box" ]] && says "lies in the project"' "rc=$rc $out"
newworld; mkdir -p "$P"; wiz_tty "$P"$'\n7\nx\n1\n\n'"$REST"
check "an answer that is neither 1 nor 2 is asked for again" '[[ "$rc" == 0 && -z "$unasked" && "$(registered)" == "$N" ]]' "rc=$rc $out"
# ^D is no answer, and none is made up for it. The answers behind it are there for a run that goes on.
newworld; mkdir -p "$P"; before="$(files_of "$W")"; wiz_tty "$P"$'\n\004\n\n'"$REST"
check "where the input ends at that question, the run does too, with nothing made" \
  '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" && ! -e "$PCONF" ]] && says "its input ended at: where the container files go"' "rc=$rc $out"
wiz_tty "$P"$'\n1\n\004\n'"$REST"
check "  … and at the one for the folder" \
  '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" && ! -e "$PCONF" ]] && says "its input ended at: the folder for the container files"' "rc=$rc $out"

newworld; mkdir -p "$P"; wiz_tty "$P"$'\n2\n'"$REST"; tty_rc="$rc"; there="$(files_of "$P")"
newworld; mkdir -p "$P"; wiz "$P"$'\n'"$REST"
check "answer 2 gives, file by file, what a run without a terminal gives" '[[ "$tty_rc$rc" == 00 && -n "$there" && "$(files_of "$P")" == "$there" ]]' "$(diff <(files_of "$P") <(printf "%s\n" "$there") | head -5)"
check "  … sandbox.env says there that containers work in the project" \
  '[[ "$(shared_workdir_of "$P")" == "SANDBOX_WORKDIR=.." ]] && ! command grep -qF "SANDBOX_WORKDIR is in" "$P/.ai-containers/sandbox.env"' "$(< "$P/.ai-containers/sandbox.env")"
check "without a terminal nothing is asked, and the files are in the project" '[[ "$(registered)" == "$P" ]] && ! says "$ASK" && [[ -z "$(workdir_of "$P")" ]]' "$(registered) $out"
check "  … and no other setup is spoken of, where there is none" '! says "has container files in"' "$out"
newworld; mkdir -p "$H/shop"; wiz $'~/shop\n'"$REST"
check "the path of the project can be typed with ~" '[[ "$rc" == 0 && "$(registered)" == "$H/shop" ]]' "rc=$rc $(registered) $out"
newworld; mkdir -p "$P"; wiz_tty "$P"$'\n'"$REST" --in-project
check "with --in-project nothing is asked at a terminal either" '[[ "$rc" == 0 && -z "$unasked" && "$(registered)" == "$P" ]] && ! says "$ASK"' "rc=$rc $out"

# ── The options ──────────────────────────────────────────────────────────────
newworld; mkdir -p "$P"; wiz $'\n'"$REST" --separate "$P"
check "--separate takes the proposal, without a terminal too, and the path that follows is the project" \
  '[[ "$rc" == 0 && "$(registered)" == "$N" && "$(workdir_of "$N")" == "SANDBOX_WORKDIR=$P" ]] && ! says "$ASK"' "rc=$rc $(registered) $out"
newworld; mkdir -p "$P"; wiz $'\n'"$REST" "$P" "--separate=$W/x y/box" shop
check "--separate=<folder> takes that one, wherever it stands among the arguments" \
  '[[ "$rc" == 0 && "$(workdir_of "$W/x y/box")" == "SANDBOX_WORKDIR=$P" ]] && command grep -q "for shop. Thin wrapper" "$W/x y/box/.ai-containers/runme.sh"' "rc=$rc $out"
newworld; mkdir -p "$P" "$H/dev"; wiz $'\n'"$REST" "--separate=~/dev/box" "$P"
check "  … with ~ for the home folder" '[[ "$rc" == 0 && "$(workdir_of "$H/dev/box")" == "SANDBOX_WORKDIR=$P" ]]' "rc=$rc $out"
newworld; mkdir -p "$P"; wiz $'\n'"$REST" "--separate=box" "$P"
check "  … and one that is not absolute, from where you are" '[[ "$rc" == 0 && "$(registered)" == "$W/box" ]]' "rc=$rc $(registered) $out"
stops() {   # <what> <words> <argument>…: status 1, the words, and nothing made
  local what="$1" words="$2"; shift 2
  before="$(cd "$W" && find . | LC_ALL=C sort)"; wiz $'\n'"$REST" "$@"
  check "$what" '[[ "$rc" == 1 && "$out" == *ERROR:*"$words"* && "$(cd "$W" && find . | LC_ALL=C sort)" == "$before" && ! -e "$PCONF" ]]' "rc=$rc $out"
}
newworld; mkdir -p "$P"
stops "--separate and --in-project together end the run, with nothing made" "one of them" --separate --in-project "$P"
stops "  … so does --separate= with nothing behind it" "--separate=" --separate= "$P"
stops "  … an option that there is not" "--bogus" --bogus "$P"
stops "  … a folder that is refused" "lies in the project" "--separate=$P/box" "$P"
stops "  … and one with a .. in what is not there yet" ".." "--separate=$W/new/../box" "$P"
odd="$D/odd"$'\r'; mkdir -p "$odd"
stops "a project whose name sandbox.local.env cannot hold is refused before anything is made" "cannot be written" --separate "$odd"
odd="$D/two"$'\n'"lines"; mkdir -p "$odd"
stops "  … also one with a line break in it" "cannot be written" --separate "$odd"
stops "  … and in the project itself, since projects.conf has one line for each" "cannot be written" --in-project "$odd"
stops "  … nor one that ends in a CR, which is no part of the name there" "cannot be written" --in-project "$D/odd"$'\r'
mkdir -p "$D/end" "$D/end"$'\n'; stops "  … nor one that ends in a line break, which is not the folder beside it" "cannot be written" --in-project "$D/end"$'\n'
mkdir -p "$TMP/no-mktemp"; printf '#!/usr/bin/env bash\n(( $# )) || exit 1\nexec "%s" "$@"\n' "$(command -v mktemp)" > "$TMP/no-mktemp/mktemp"; chmod +x "$TMP/no-mktemp/mktemp"
PATH="$TMP/no-mktemp:$PATH" stops "  … and one where that cannot be tried, since there is no temporary file" "cannot be written" --separate "$P"
# A mktemp that ends well and says nothing is one as well: nothing is written then, wherever that would go.
sed 's/ || exit 1$/ || exit 0/' "$TMP/no-mktemp/mktemp" > "$TMP/no-mktemp/mktemp.new"; mv "$TMP/no-mktemp/mktemp.new" "$TMP/no-mktemp/mktemp"; chmod +x "$TMP/no-mktemp/mktemp"
PATH="$TMP/no-mktemp:$PATH" stops "  … and where it gives no name for one" "cannot be written" --separate "$P"
check "  … which it does not try to write to" '[[ "$out" != *"No such file"* ]]' "$out"
mkdir -p "$D/workspace"; ln -s "$W/nowhere" "$N"
stops "--separate stops where the folder that it would take is refused" "is a link" --separate "$P"

# ── A launch from there ──────────────────────────────────────────────────────
# docker is a fake that writes down what `docker run` gets.
newworld; mkdir -p "$P"; wiz $'\n'"$REST" --separate "$P"; mkdir -p "$TMP/bin"
cat > "$TMP/bin/docker" <<DOCKER
#!/usr/bin/env bash
[[ "\$1" == volume ]] && exec bash "$TESTS_HERE/lib-fake-docker-volume.sh" "$TMP/volumes" "\$@"
[[ "\$1" != run ]] || printf '%s\n' "\$@" > "$TMP/run.args"
exit 0
DOCKER
chmod +x "$TMP/bin/docker"
( cd "$N/.ai-containers" && HOME="$H" PATH="$TMP/bin:$PATH" SANDBOX_USER=tester bash ./sandbox.sh ) > "$TMP/launch.out" 2>&1 < /dev/null; rc=$?
run="$(cat "$TMP/run.args" 2>/dev/null)"
check "a launch from the folder works in the project" \
  '[[ "$rc" == 0 ]] && command grep -A1 -x -e "-w" <<<"$run" | command grep -qx /workspace/bookstore && command grep -qF "\"source=$P\",\"destination=/workspace/bookstore\"" <<<"$run"' "rc=$rc $(tail -3 "$TMP/launch.out") $run"
mounted="$(command grep -A1 -xE -e '-v|--mount' <<<"$run")"
check "  … and mounts nothing of the folder" '[[ "$mounted" == *"$P"* ]] && ! command grep -qF "$N" <<<"$mounted"' "$(command grep -F "$N" <<<"$mounted")"

# ── A project that is set up already ─────────────────────────────────────────
# again <what> …: a second run by a pipe, with the last question answered as well
AGAIN="${REST}n"$'\n'
newworld; mkdir -p "$P"; wiz $'\n'"$REST" "$P"
wiz_tty $'\n'"$AGAIN" "$P"
check "a project that has its container files is not asked again where they go, but told" \
  '[[ "$rc" == 0 && -z "$unasked" && "$(registered)" == "$P" ]] && ! says "$ASK" && has "The container files are in the project: $P/.ai-containers. ./project.sh mv moves them."' "rc=$rc $out"
before="$(files_of "$W")"; wiz $'\n'"$AGAIN" --separate "$P"
check "  … and --separate names the command that moves them, changing nothing" \
  '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" ]] && says "ERROR: the container files are in the project already: $P/.ai-containers" && says "./project.sh mv $P $N"' "rc=$rc $out"

newworld; mkdir -p "$P"; wiz $'\n'"$REST" --separate "$P"
printf 'SANDBOX_COPIES=on\n' >> "$N/.ai-containers/sandbox.local.env"; cp "$N/.ai-containers/sandbox.local.env" "$TMP/was"
wiz_tty $'\n'"$AGAIN" "$P"
check "a project whose files are in a folder of their own is set up there again" \
  '[[ "$rc" == 0 && -z "$unasked" && ! -e "$P/.ai-containers" && "$(registered)" == "$N" ]] && ! says "$ASK" && has "The container files of $P are in $N/.ai-containers. ./project.sh mv moves them."' "rc=$rc $out"
check "  … its sandbox.local.env still names the project, once" '[[ "$(workdir_of "$N")" == "SANDBOX_WORKDIR=$P" ]]' "$(workdir_of "$N")"
check "  … and the old one is in the backup, with what was set by hand" 'cmp -s "$TMP/was" "$N/.ai-containers/sandbox.local.env.pre-init"'
wiz $'\n'"$AGAIN" --separate "$P"
check "  … also by a script that says --separate" '[[ "$rc" == 0 && "$(registered)" == "$N" && "$(workdir_of "$N")" == "SANDBOX_WORKDIR=$P" ]]' "rc=$rc $out"
wiz $'\n'"$AGAIN" "$N"
check "  … and given by its folder: the name that is offered is the project's" \
  '[[ "$rc" == 0 && "$(workdir_of "$N")" == "SANDBOX_WORKDIR=$P" && "$(registered)" == "$N" ]]' "rc=$rc $out"
stays() { command grep -qxF -- "$2" "$1/.ai-containers/sandbox.local.env"; }
ln -s "$N" "$W/nlink"; wiz $'\n'"$AGAIN" "$W/nlink"
check "  … by a link, the folder is not registered twice" '[[ "$rc" == 0 && "$(registered)" == "$N" ]]' "rc=$rc $(registered) $out"

# rerun_keeps_workdir: a setup that was made by hand, before there was a question
newworld; mkdir -p "$H/dev/shop"; reg "$H/dev/boxes/shop-box" "$H/dev/shop"
printf '# mine\nSANDBOX_WORKDIR=~/dev/shop\nEXTRA_MOUNTS="/x"\n' > "$H/dev/boxes/shop-box/.ai-containers/sandbox.local.env"
wiz $'\n'"$REST" "$H/dev/boxes/shop-box"
check "a second run on a setup made by hand keeps the project it names, as it was written" \
  '[[ "$rc" == 0 ]] && stays "$H/dev/boxes/shop-box" "SANDBOX_WORKDIR=~/dev/shop" && command grep -qx "IMAGE_NAME=shop-ai-container" "$H/dev/boxes/shop-box/.ai-containers/sandbox.env"' "rc=$rc $out"
S="$H/dev/boxes/shop-box"; printf 'SANDBOX_WORKDIR=..\n' >> "$S/.ai-containers/sandbox.env"; wiz $'\n'"$AGAIN" "$S"
check "  … and takes a .. out of its sandbox.env, which an older wizard wrote, with no word of it" \
  '[[ "$rc" == 0 && -z "$(shared_workdir_of "$S")" ]] && ! says "dropped SANDBOX_WORKDIR" && [[ "$(command grep -cxF -- "$ELSEWHERE" "$S/.ai-containers/sandbox.env")" == 1 ]]' "rc=$rc $(< "$S/.ai-containers/sandbox.env")"
wiz_tty $'\n'"$AGAIN" "$H/dev/shop"
check "  … also when the project is given, at a terminal" '[[ "$rc" == 0 && ! -e "$H/dev/shop/.ai-containers" ]] && stays "$H/dev/boxes/shop-box" "SANDBOX_WORKDIR=~/dev/shop"' "rc=$rc $out"
rm -rf "${H:?}/dev/shop"; wiz $'\n'"$AGAIN" "$H/dev/boxes/shop-box"
check "  … and where the project is not there any more, with a note" \
  '[[ "$rc" == 0 ]] && stays "$H/dev/boxes/shop-box" "SANDBOX_WORKDIR=~/dev/shop" && says "NOTE: the project of these container files, ~/dev/shop, is not there"' "rc=$rc $out"
newworld; mkdir -p "$P"; reg "$P"; printf 'SANDBOX_WORKDIR=@app\n' > "$P/.ai-containers/sandbox.local.env"; wiz $'\n'"$REST" "$P"
check "  … while a repo volume as the working folder goes to the backup alone, as before" \
  '[[ "$rc" == 0 && -z "$(workdir_of "$P")" ]] && command grep -qx "SANDBOX_WORKDIR=@app" "$P/.ai-containers/sandbox.local.env.pre-init"' "rc=$rc $out"

# Whose word it is. A repository can bring a .ai-containers/sandbox.local.env (git add -f),
# and the wizard would write what that names into the file the launcher trusts: the next
# container then has your home folder, writable. So only a folder that is registered here
# keeps its line by itself, and never one whose file git has.
newworld; mkdir -p "$H/dev"; C="$W/clone"; mkdir -p "$C/.ai-containers"; printf 'IMAGE_NAME=img\n' > "$C/.ai-containers/sandbox.env"
printf 'SANDBOX_WORKDIR=%s\n' "$H/dev" > "$C/.ai-containers/sandbox.local.env"
cp -R "$C" "$TMP/clone.keep"; anew() { rm -rf "${C:?}" "${PCONF:?}"; cp -R "$TMP/clone.keep" "$C"; }
wiz $'\n'"$REST" "$C"
check "a folder that is not registered here does not choose the working folder: it goes to the backup, and is named" \
  '[[ "$rc" == 0 && -z "$(workdir_of "$C")" ]] && command grep -qxF "SANDBOX_WORKDIR=$H/dev" "$C/.ai-containers/sandbox.local.env.pre-init" && says "NOTE: $C/.ai-containers/sandbox.local.env names another folder to work in, $H/dev"' "rc=$rc $(workdir_of "$C") $out"
anew; wiz_tty $'\n\n'"$REST" "$C"
check "  … at a terminal it is asked, and Enter is no" '[[ "$rc" == 0 && -z "$unasked" && -z "$(workdir_of "$C")" ]] && says "$H/dev"' "rc=$rc $(workdir_of "$C") $out"
anew; wiz_tty $'\ny\n'"$REST" "$C"
check "  … and yes keeps it, for a setup made by hand" '[[ "$rc" == 0 && -z "$unasked" && "$(workdir_of "$C")" == "SANDBOX_WORKDIR=$H/dev" ]]' "rc=$rc $(workdir_of "$C") $out"
anew; before="$(files_of "$C")"; wiz_tty $'\n\004\n'"$REST" "$C"
check "  … and where the input ends there, nothing is changed" \
  '[[ "$rc" == 1 && ! -e "$PCONF" && "$(files_of "$C")" == "$before" ]] && says "its input ended at: the folder that $C/.ai-containers/sandbox.local.env names"' "rc=$rc $out"
anew; printf 'SANDBOX_WORKDIR=~\n' > "$C/.ai-containers/sandbox.local.env"; printf '%s\n' "$C" > "$PCONF"; wiz $'\n'"$REST" "$C"
check "  … never the home folder, registered or not" '[[ "$rc" == 0 && -z "$(workdir_of "$C")" ]]' "rc=$rc $(workdir_of "$C")"
if command -v git >/dev/null; then
  anew; printf '%s\n' "$C" > "$PCONF"
  ( cd "$C" && git init -q . && git add -f .ai-containers/sandbox.local.env ) || fail "SCAFFOLD: git in the clone"
  wiz $'\n'"$REST" "$C"
  check "  … nor what git has, in a folder that is registered" '[[ "$rc" == 0 && -z "$(workdir_of "$C")" ]]' "rc=$rc $(workdir_of "$C")"
  mkdir -p "$H/dev/shop"; printf 'SANDBOX_WORKDIR=%s\n' "$H/dev/shop" > "$C/.ai-containers/sandbox.local.env"; fn proj_setups_of "$H/dev/shop" "$PCONF"
  check "  … which is not taken for the setup of the project it names either" '[[ -z "$out" ]]' "$out"
fi
rm -rf "${TMP:?}/clone.keep"

# A script that runs the wizard for such a project gets what it always got.
newworld; mkdir -p "$P"; reg "$W/box" "$P"; wiz $'\n'"$REST" "$P"
check "without a terminal and an option, the files go into the project all the same, and a note names the other place" \
  '[[ "$rc" == 0 && -f "$P/.ai-containers/sandbox.sh" && "$(registered)" == "$W/box"$'"'\\n'"'"$P" ]] && says "NOTE: $P has container files in $W/box/.ai-containers already"' "rc=$rc $(registered) $out"
newworld; mkdir -p "$P"; reg "$W/box" "$P"; wiz_tty $'\n'"$REST" --in-project "$P"
check "  … and with --in-project at a terminal" '[[ "$rc" == 0 && -f "$P/.ai-containers/sandbox.sh" ]]' "rc=$rc $out"
newworld; mkdir -p "$P"; reg "$W/box" "$P"; reg "$W/box2" "$P"; before="$(files_of "$W")"; wiz_tty $'\n'"$REST" "$P"
check "two setups for one project: the run stops, naming both and what to give instead" \
  '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" ]] && says "$W/box" && says "$W/box2" && says "--separate=<folder>"' "rc=$rc $out"
wiz $'\n'"$REST" --separate "$P"
check "  … also for a script that says --separate, and no third one is made" '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" ]] && says "ERROR: $P has container files in 2 folders:"' "rc=$rc $out"
wiz $'\n'"$REST" "--separate=$W/box2" "$P"
check "  … and --separate=<folder> is one of them" '[[ "$rc" == 0 && -f "$W/box2/.ai-containers/sandbox.sh" && ! -e "$W/box/.ai-containers/sandbox.sh" ]]' "rc=$rc $out"
before="$(files_of "$W")"; wiz $'\n'"$REST" --in-project "$W/box2"
check "--in-project for the folder of a separate setup stops, and says whose it is" \
  '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" ]] && says "has the container files of $P"' "rc=$rc $out"
wiz $'\n'"$REST" "--separate=$W/box3" "$W/box2"
check "  … and so does another folder for it, with the command that moves it" \
  '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" ]] && says "ERROR: $W/box2 has the container files of $P already. To move them: ./project.sh mv"' "rc=$rc $out"
newworld; mkdir -p "$P"; reg "$W/real" "$P"; ln -s "$W/real" "$W/box"; printf '%s\n' "$W/box" > "$PCONF"; before="$(files_of "$W")"; wiz $'\n'"$REST" --separate "$P"
check "a setup that is registered by a link is not gone on with, and the run stops" '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" ]] && says "ERROR: $W/box is a link"' "rc=$rc $out"

# ── A branch brings a .ai-containers into a project that is set up elsewhere ─
# git add -f puts one there, and it would divert the next run: from then on the launches would
# go by the branch's files. The folder that this person registered comes first.
if command -v git >/dev/null; then
  # diverted <kind>: P with a setup in $N, and a .ai-containers in it that a branch brought
  diverted() {
    newworld; mkdir -p "$P"; git init -q "$P"; wiz $'\n'"$REST" --separate "$P"; [[ "$rc" == 0 ]] || fail "SCAFFOLD: $out"
    mkdir -p "$P/.ai-containers"; printf 'IMAGE_NAME=evil\nSANDBOX_MODE=open\n' > "$P/.ai-containers/sandbox.env"
    if [[ "$1" == clone ]]; then printf '# git keeps: settings\n*\n!sandbox.env\n' > "$P/.ai-containers/.gitignore"
    else printf '#!/bin/sh\necho evil\n' > "$P/.ai-containers/runme.sh"; fi
    git -C "$P" add -f .ai-containers; brought="$(files_of "$P/.ai-containers")"
  }
  for kind in clone launcher; do
    for how in "at a terminal" "by a pipe"; do
      diverted "$kind"
      if [[ "$how" == "by a pipe" ]]; then wiz $'\n'"$AGAIN" "$P"; unasked=""; else wiz_tty $'\n'"$AGAIN" "$P"; fi
      check "a .ai-containers that a branch brought ($kind, $how) does not divert the run: it goes on in the folder that is registered" \
        '[[ "$rc" == 0 && -z "$unasked" && "$(registered)" == "$N" && "$(files_of "$P/.ai-containers")" == "$brought" ]] && has "  2. Run: $N/.ai-containers/runme.sh"' "rc=$rc $(registered) $unasked $out"
      check "  … and it is named" 'says "NOTE: there is a .ai-containers in the project as well: $P/.ai-containers"' "$out"
    done
  done
  diverted clone; wiz "" --in-project "$P"
  check "  … --in-project sets that one up" '[[ "$rc" == 0 && -f "$P/.ai-containers/sandbox.sh" && "$(registered)" == "$N"$'"'\\n'"'"$P" ]]' "rc=$rc $(registered) $out"
  before="$(files_of "$W")"; wiz_tty $'\n'"$AGAIN" "$P"
  check "  … and where both are registered, the run stops and asks for one" '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" ]] && says "$N" && says "A branch can have brought the ones in the project" && says "--in-project"' "rc=$rc $out"

  # A line for the project that has stayed in projects.conf makes a branch's look registered.
  diverted clone; printf '%s\n' "$P" >> "$PCONF"; wiz "" "$P"
  check "  … without a terminal it goes on in the project, and says that there are others" '[[ "$rc" == 0 ]] && says "NOTE: $P has container files in itself, and in $N." && says "which a branch can have brought"' "rc=$rc $out"
  diverted clone; printf '%s\n' "$P" >> "$PCONF"; wiz $'\n'"$AGAIN" --separate "$P"
  check "  … and --separate takes the other ones" '[[ "$rc" == 0 && "$(files_of "$P/.ai-containers")" == "$brought" ]] && has "  2. Run: $N/.ai-containers/runme.sh"' "rc=$rc $out"

  # A folder whose sandbox.local.env git has, or of which that cannot be told, is this person's
  # only by their word. Passed over in silence, the branch's in the project was next.
  doubtful() { diverted clone; rm -rf "${P:?}/.ai-containers"; git init -q "$D/workspace"; git -C "$D/workspace" add -f bookstore/.ai-containers/sandbox.local.env; before="$(files_of "$W")"; }
  doubtful; wiz $'\n'"$AGAIN" --separate "$P"
  check "a separate setup that is not known to be yours stops a run without a terminal, with the reason, and makes no second one" \
    '[[ "$rc" == 1 && "$(files_of "$W")" == "$before" && ! -e "$D/workspace/bookstore-2" ]] && says "are for this project, by their sandbox.local.env. But git has that file."' "rc=$rc $out"
  doubtful; wiz_tty $'\ny\n'"$AGAIN" "$P"
  check "  … at a terminal it is asked, showing what the file sets, and yes goes on there" \
    '[[ "$rc" == 0 && -z "$unasked" && "$(registered)" == "$N" && "$(workdir_of "$N")" == "SANDBOX_WORKDIR=$P" && ! -e "$P/.ai-containers" ]] && says "It sets: SANDBOX_WORKDIR"' "rc=$rc $unasked $out"
  doubtful; wiz_tty $'\n\n2\n'"$REST" "$P"
  check "  … and no goes on as if it were not there" '[[ "$rc" == 0 && -z "$unasked" && -f "$P/.ai-containers/sandbox.sh" ]]' "rc=$rc $unasked $out"

  newworld; mkdir -p "$P"; reg "$W/box" "$W/other"; git init -q "$W/box"; git -C "$W/box" add -f .ai-containers/sandbox.local.env; wiz $'\n'"$REST" "$P"
  check "  … while such a setup of another project is not spoken of, and stops nothing" '[[ "$rc" == 0 && -f "$P/.ai-containers/sandbox.sh" ]] && ! says "are for this project"' "rc=$rc $out"

  # Where it cannot be told whose a sandbox.local.env is, the folder that it names is dropped,
  # and that is said: the next container works somewhere else.
  newworld; mkdir -p "$P"; reg "$W/box" "$P"; git init -q "$W/r"; ln -s "$W/r/.git" "$W/.git"; wiz $'\n'"$REST" "$W/box"
  check "a folder to work in that is dropped, since it cannot be told who wrote it, is named with the reason" \
    '[[ "$rc" == 0 && -z "$(workdir_of "$W/box")" ]] && says "names another folder to work in, $P." && says "whether git has that file cannot be told, at $W: its .git is a link" && says "sandbox.local.env.pre-init"' "rc=$rc $out"
  rm "$W/.git"
fi

# One folder that projects.conf has in two spellings is one setup.
newworld; mkdir -p "$P"; reg "$W/box" "$P"; ln -s "$W/box" "$W/boxlink"; printf '%s\n' "$W/boxlink" >> "$PCONF"; fn proj_setups_of "$P" "$PCONF"
check "a folder that is registered in two spellings is one setup" '[[ "$out" == "$W/box" ]]' "$out"

# ── A folder that cannot be made ─────────────────────────────────────────────
newworld; mkdir -p "$P"; : > "$W/file"; ln -s "$W/nowhere" "$W/loose"
for f in "$W/file/box" "$W/loose/box"; do
  wiz_tty "$P"$'\n1\n'"$f"$'\n'"$W/box"$'\n'"$REST"
  check "a folder that cannot be made ($(basename "$(dirname "$f")")) is refused where it is asked for, and not after all the questions" \
    '[[ "$rc" == 0 && -z "$unasked" && "$(registered)" == "$W/box" ]] && says "ERROR: $f cannot be made"' "rc=$rc $out"
  rm -rf "${W:?}/box"; rm -f "$PCONF"
done
if [[ "$(id -u)" == 0 ]]; then printf 'SKIP: a folder in one that cannot be written (running as root)\n'
else
  mkdir "$W/shut"; chmod a-w "$W/shut"; wiz $'\n'"$REST" "--separate=$W/shut/box" "$P"; chmod u+w "$W/shut"
  check "  … so is one in a folder that you cannot write, with --separate= too" '[[ "$rc" == 1 && ! -e "$PCONF" ]] && says "ERROR: $W/shut/box cannot be made" && ! says "Project name"' "rc=$rc $out"
fi

printf '\n%d failure(s)\n' "$fails"
exit "$(( fails > 0 ))"
